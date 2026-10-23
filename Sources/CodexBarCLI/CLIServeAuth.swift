import AgentBarKit
import CodexBarCore
import Crypto
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

struct SwiftCryptoTokenHasher: APITokenHashing {
    func digest(of token: String) -> APITokenDigest {
        // SHA-256 always produces the 32 bytes required by APITokenDigest.
        APITokenDigest(bytes: Array(SHA256.hash(data: Data(token.utf8))))!
    }
}

enum CLIServeSecurity {
    /// Normalizes the bind host for the IPv4 socket layer; `localhost` binds `127.0.0.1`.
    static func bindHost(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.lowercased() == "localhost" ? "127.0.0.1" : trimmed
    }

    static func isLoopbackHost(_ host: String) -> Bool {
        let normalized = self.bindHost(host)
        return self.isSupportedIPv4BindHost(normalized) && normalized.hasPrefix("127.")
    }

    static func isTailscaleIPv4(_ host: String) -> Bool {
        guard self.isSupportedIPv4BindHost(host) else { return false }
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        return octets[0] == 100 && (64...127).contains(octets[1])
    }

    static func isSupportedIPv4BindHost(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty,
                  part.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                  let value = UInt8(part)
            else {
                return false
            }
            return String(value) == part
        }
    }

    /// Only validated Tailscale binds extend the loopback Host allowlist. Unsupported
    /// bind addresses fail closed here as well as being refused by the bind policy.
    static func allowedHosts(
        forBindHost bindHost: String,
        additionalHosts: Set<String> = []) -> CLILocalHTTPAllowedHosts
    {
        let normalized = bindHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard self.isTailscaleIPv4(normalized) else { return .loopbackOnly }
        return .loopbackAnd(additionalHosts.union([normalized]))
    }
}

enum CLIServeBindPolicy {
    struct Binding: Equatable, Sendable {
        let host: String
        let allowedHosts: CLILocalHTTPAllowedHosts
    }

    enum Error: LocalizedError, Equatable {
        case refusedHost(String)
        case tailscaleNotFound
        case multipleTailscaleAddresses
        case invalidAllowedHost(String)
        case allowedHostsRequireTailscale

        var errorDescription: String? {
            switch self {
            case let .refusedHost(host):
                "Refusing to bind '\(host)': agentbar serve binds only this Mac's Tailscale IPv4 "
                    + "(100.64.0.0/10) or an explicit loopback address."
            case .tailscaleNotFound:
                "Tailscale IPv4 not found; is Tailscale up? Pass --host 127.0.0.1 for local-only."
            case .multipleTailscaleAddresses:
                "Multiple Tailscale IPv4 addresses found; pass --host <ip> to select one."
            case let .invalidAllowedHost(host):
                "Invalid --allowed-host '\(host)': use a hostname with ASCII letters, digits and hyphens, "
                    + "separated by dots (no scheme, port or path)."
            case .allowedHostsRequireTailscale:
                "--allowed-host is supported only with a Tailscale bind; remove it for local-only mode."
            }
        }
    }

    static func resolve(
        host: String,
        allowedHosts: [String] = [],
        interfaceAddresses: () -> [(name: String, ipv4: String)] = Self.systemInterfaceAddresses) throws -> Binding
    {
        let normalized = CLIServeSecurity.bindHost(host)
        if CLIServeSecurity.isLoopbackHost(normalized) {
            guard allowedHosts.isEmpty else { throw Error.allowedHostsRequireTailscale }
            return Binding(host: normalized, allowedHosts: .loopbackOnly)
        }
        guard normalized == "tailscale" || CLIServeSecurity.isTailscaleIPv4(normalized) else {
            throw Error.refusedHost(host)
        }

        let names = try Set(allowedHosts.map { try self.normalizedAllowedHost($0) })
        let candidates = Set(interfaceAddresses().compactMap { address -> String? in
            guard self.isTailscaleInterface(address.name), CLIServeSecurity.isTailscaleIPv4(address.ipv4) else {
                return nil
            }
            return address.ipv4
        })
        let bindHost: String
        if normalized == "tailscale" {
            guard !candidates.isEmpty else { throw Error.tailscaleNotFound }
            guard candidates.count == 1, let candidate = candidates.first else {
                throw Error.multipleTailscaleAddresses
            }
            bindHost = candidate
        } else {
            guard candidates.contains(normalized) else { throw Error.refusedHost(host) }
            bindHost = normalized
        }
        return Binding(
            host: bindHost,
            allowedHosts: CLIServeSecurity.allowedHosts(forBindHost: bindHost, additionalHosts: names))
    }

    private static func normalizedAllowedHost(_ host: String) throws -> String {
        let normalized = host.lowercased()
        let labels = normalized.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.allSatisfy({ $0 < 128 }), !normalized.isEmpty, normalized.utf8.count <= 253,
              labels.allSatisfy({ label in
                  !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
                      label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              })
        else {
            throw Error.invalidAllowedHost(host)
        }
        return normalized
    }

    private static func isTailscaleInterface(_ name: String) -> Bool {
        #if os(macOS)
        name.hasPrefix("utun")
        #else
        name.hasPrefix("tailscale")
        #endif
    }

    /// Enumerates local IPv4 addresses without opening sockets or resolving DNS.
    /// Lookup failure returns no candidates, so auto-detection refuses startup.
    static func systemInterfaceAddresses() -> [(name: String, ipv4: String)] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return [] }
        defer { freeifaddrs(head) }

        var addresses: [(name: String, ipv4: String)] = []
        var current: UnsafeMutablePointer<ifaddrs>? = head
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            guard let socketAddress = entry.pointee.ifa_addr,
                  Int32(socketAddress.pointee.sa_family) == AF_INET,
                  let name = entry.pointee.ifa_name
            else { continue }
            var address = socketAddress.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count)) != nil else { continue }
            guard let ipv4 = String(bytes: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8)
            else { continue }
            addresses.append((name: String(cString: name), ipv4: ipv4))
        }
        return addresses
    }
}

extension CodexBarCLI {
    /// Raw startup tokens grant read access only; scoped records are handled by APIAuthorizer.
    static func makeServeAuthorizer(
        bearer: String?,
        name: String = "env",
        clock: any AgentBarClock = SystemClock()) -> APIAuthorizer
    {
        let hasher = SwiftCryptoTokenHasher()
        let records = bearer.map {
            [APITokenRecord(name: name, digest: hasher.digest(of: $0), scopes: [.read], createdAt: clock.now())]
        } ?? []
        return APIAuthorizer(records: records, hasher: hasher, clock: clock)
    }
}

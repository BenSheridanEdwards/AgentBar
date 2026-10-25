import Foundation

/// Identity must be checked by the caller before comparing refresh material from the same account.
package enum CredentialFreshness {
    package enum Format { case codex, grok }

    package static func newest(live: Data, managed: Data, format: Format) throws -> Data {
        if live == managed { return live }
        let lhs = try self.evidence(live, format: format)
        let rhs = try self.evidence(managed, format: format)
        // Refresh time is stronger evidence than expiry (token lifetimes can change).
        for (left, right) in [(lhs.refreshed, rhs.refreshed), (lhs.expires, rhs.expires)] {
            if let left, let right, left != right { return right > left ? managed : live }
        }
        if lhs.refresh == rhs.refresh { return live }
        // Neither copy can safely invalidate the other when rotation order is unknown.
        throw ManagedPrivateDirectoryError.unsafe
    }

    private struct Evidence {
        let refresh: String?
        let refreshed: Double?
        let expires: Double?
    }

    private static func evidence(_ data: Data, format: Format) throws -> Evidence {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        let value: [String: Any]
        switch format {
        case .codex: value = root["tokens"] as? [String: Any] ?? root
        case .grok:
            let scope = try GrokCredentialsStore.parse(data: data).scope
            value = root[scope] as? [String: Any] ?? root
        }
        let access = value["access_token"] as? String ?? value["accessToken"] as? String ?? value["key"] as? String
        return Evidence(
            refresh: value["refresh_token"] as? String ?? value["refreshToken"] as? String,
            refreshed: self
                .time(root["last_refresh"] ?? value["last_refresh"] ?? value["lastRefresh"] ?? value["create_time"]),
            expires: self.time(value["expires_at"] ?? value["expiresAt"]) ?? self.jwtExpiry(access))
    }

    private static func time(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        guard let string = value as? String else { return nil }
        return Double(string) ?? ISO8601DateParser.parse(string)?.timeIntervalSince1970
    }

    private static func jwtExpiry(_ token: String?) -> Double? {
        guard let parts = token?.split(separator: "."), parts.count > 1 else { return nil }
        var encoded = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return self.time(payload["exp"])
    }
}

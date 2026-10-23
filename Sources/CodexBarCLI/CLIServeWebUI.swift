import CodexBarCore
import Crypto
import Foundation

enum CLIServeWebUI {
    static func response() -> CLILocalHTTPResponse {
        CLILocalHTTPResponse(
            status: .ok,
            body: Data(self.renderedHTML.utf8),
            contentType: "text/html; charset=utf-8",
            extraHeaders: [
                ("Cache-Control", "no-store"),
                ("Content-Security-Policy", self.contentSecurityPolicy),
            ])
    }

    /// Serves an embedded provider brand icon for the web dashboard. Icons are
    /// static brand art without account data, so the route needs no auth.
    static func iconResponse(name: String) -> CLILocalHTTPResponse? {
        guard let base64 = CLIServeProviderIcons.base64ByResourceName[name],
              let data = Data(base64Encoded: base64)
        else {
            return nil
        }
        return CLILocalHTTPResponse(
            status: .ok,
            body: data,
            contentType: "image/svg+xml",
            extraHeaders: [("Cache-Control", "no-store")])
    }

    /// Hash the rendered bodies once so changes to either inline block cannot stale the policy.
    static let contentSecurityPolicy: String = {
        let restrictions = "base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        guard let scriptHash = CLIServeWebUI.inlineContentHash(tag: "script"),
              let styleHash = CLIServeWebUI.inlineContentHash(tag: "style")
        else {
            return "default-src 'none'; \(restrictions)"
        }
        return "default-src 'none'; script-src 'sha256-\(scriptHash)'; style-src 'sha256-\(styleHash)'; "
            + "img-src 'self' data:; connect-src 'self'; \(restrictions)"
    }()

    private static func inlineContentHash(tag: String) -> String? {
        guard let opening = self.renderedHTML.range(of: "<\(tag)>"),
              let closing = self.renderedHTML.range(
                  of: "</\(tag)>", range: opening.upperBound..<self.renderedHTML.endIndex)
        else { return nil }
        let body = self.renderedHTML[opening.upperBound..<closing.lowerBound]
        return Data(SHA256.hash(data: Data(body.utf8))).base64EncodedString()
    }

    /// Provider-id → icon URL map injected into the page. Only providers whose
    /// descriptor icon is actually embedded appear; the UI falls back to a
    /// neutral dot for the rest.
    private static let renderedHTML: String = {
        var icons: [String: String] = [:]
        for provider in UsageProvider.allCases {
            let resource = ProviderDescriptorRegistry.descriptor(for: provider).branding.iconResourceName
            if CLIServeProviderIcons.base64ByResourceName[resource] != nil {
                icons[provider.rawValue] = "/icons/\(resource).svg"
            }
        }
        let encoder = JSONEncoder()
        // Sorted for deterministic output; unescaped slashes keep the inline
        // script readable and the URLs greppable in tests.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = (try? encoder.encode(icons)).flatMap { String(bytes: $0, encoding: .utf8) } ?? "{}"
        return html.replacingOccurrences(of: "__PROVIDER_ICON_URLS__", with: json)
    }()
}

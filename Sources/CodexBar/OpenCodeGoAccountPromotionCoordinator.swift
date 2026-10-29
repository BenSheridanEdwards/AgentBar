import CodexBarCore
import Foundation

/// App-only promotion of saved API keys. Usage cookies cannot authenticate the OpenCode CLI.
struct OpenCodeGoAccountPromotionCoordinator: Sendable {
    let authURL: URL
    let databaseURL: URL
    let audit: AppAccountSwitchAudit
    @ProcessEnvironment var environment: [String: String] = [:]

    static func disabledReason(account: ProviderTokenAccount) -> String? {
        // Provider-specific by design: Only Go CLI API keys can be promoted; usage cookies cannot authenticate the CLI.
        TokenAccountSupportCatalog.envOverride(for: .opencodego, token: account.token) == nil
            ? "This account contains a usage cookie, not an OpenCode Go CLI API key." : nil
    }

    func isLive(account: ProviderTokenAccount) throws -> Bool {
        guard let key = self.key(account) else { return false }
        return try self.currentKey() == key
    }

    func currentKey() throws -> String? {
        if let current = try OpenCodeGoLiveCredentialDatabase(databaseURL: self.databaseURL).currentKey() {
            return current
        }
        guard let data = try AppLiveCredentialFile.read(self.authURL),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entry = root["opencode-go"] as? [String: Any]
        else { return nil }
        return entry["type"] as? String == "api" ? entry["key"] as? String : nil
    }

    @discardableResult
    @concurrent
    func promote(
        account: ProviderTokenAccount,
        fromID: String? = nil,
        knownAccounts: [ProviderTokenAccount] = []) async throws -> String?
    {
        var displacedID = fromID
        let recordCurrentKey: (String?) -> Void = { currentKey in
            guard !knownAccounts.isEmpty else { return }
            displacedID = knownAccounts.first { currentKey != nil && self.key($0) == currentKey }?.id.uuidString
        }
        do {
            guard let key = self.key(account) else {
                throw AppAccountPromotionError(message: Self.disabledReason(account: account) ?? "API key unavailable.")
            }
            guard self.environment["OPENCODE_API_KEY"]?.isEmpty ?? true else {
                throw AppAccountPromotionError(message: "Unset OPENCODE_API_KEY before switching the live Go account.")
            }
            try ManagedCodexAccountLock.withLock(at: self.authURL.appendingPathExtension("agentbar.lock")) {
                if try !OpenCodeGoLiveCredentialDatabase(databaseURL: self.databaseURL)
                    .promote(key: key, onCurrentKey: recordCurrentKey)
                {
                    try self.promoteJSON(key: key, onCurrentKey: recordCurrentKey)
                }
            }
        } catch {
            // Provider-specific by design: Go audits token-account UUIDs and reports CLI restarts.
            await self.audit.record(
                provider: .opencodego,
                targetID: account.id.uuidString,
                fromID: displacedID,
                succeeded: false,
                refusal: AppAccountSwitchAudit.refusal(for: error))
            throw AppAccountPromotionError(
                message: (error as? AppAccountPromotionError)?.message
                    ?? "Could not safely switch OpenCode Go. Check saved authentication and retry.",
                refusal: AppAccountSwitchAudit.refusal(for: error))
        }
        let audited = await self.audit.record(
            provider: .opencodego,
            targetID: account.id.uuidString,
            fromID: displacedID,
            succeeded: true)
        return AppAccountSwitchAudit.restartWarning(provider: "opencode", audited: audited)
    }

    private func key(_ account: ProviderTokenAccount) -> String? {
        TokenAccountSupportCatalog.envOverride(for: .opencodego, token: account.token)?["OPENCODE_API_KEY"]
    }

    private func promoteJSON(key: String, onCurrentKey: (String?) -> Void) throws {
        let original = try AppLiveCredentialFile.read(self.authURL)
        var root: [String: Any] = [:]
        if let original {
            guard let decoded = try JSONSerialization.jsonObject(with: original) as? [String: Any] else {
                throw AppAccountPromotionError(message: "OpenCode authentication is not a valid object.")
            }
            if let entry = decoded["opencode-go"] as? [String: Any], entry["type"] as? String != "api" {
                throw AppAccountPromotionError(
                    message: "The live Go credential is not an API key. Select a key login in OpenCode first.")
            }
            root = decoded
        }
        onCurrentKey((root["opencode-go"] as? [String: Any])?["key"] as? String)
        if let original { try AppLiveCredentialFile.backup(original, beside: self.authURL) }
        root["opencode-go"] = ["type": "api", "key": key]
        let replacement = try JSONSerialization.data(
            withJSONObject: root,
            options: [.sortedKeys, .withoutEscapingSlashes])
        try AppLiveCredentialFile.write(replacement, to: self.authURL) {
            guard try AppLiveCredentialFile.read(self.authURL) == original else {
                throw AppAccountPromotionError(message: "OpenCode authentication changed. Try again.")
            }
        }
    }
}

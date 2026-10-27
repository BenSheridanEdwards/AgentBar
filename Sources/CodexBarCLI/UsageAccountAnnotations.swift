import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

/// Legacy usage JSON withholds note text. Account list JSON uses shared identity redaction instead.
struct UsageAccountAnnotationPayload: Encodable, Sendable {
    var accountKey: String
    var status: AccountStatus?
    var expiresAt: AccountExpiry?
    var note: String?

    init(_ mapping: AccountMapping) {
        self.accountKey = mapping.accountKey.rawValue
        self.status = mapping.status
        self.expiresAt = mapping.expiresAt
        self.note = mapping.note
    }

    private enum CodingKeys: String, CodingKey {
        case accountKey, status, expiresAt, note
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.accountKey, forKey: .accountKey)
        if let status = self.status {
            try container.encode(status, forKey: .status)
        } else {
            try container.encodeNil(forKey: .status)
        }
        if let expiresAt = self.expiresAt {
            try container.encode(expiresAt, forKey: .expiresAt)
        } else {
            try container.encodeNil(forKey: .expiresAt)
        }
        if self.note == nil {
            try container.encodeNil(forKey: .note)
        } else {
            try container.encode(AccountAnnotationSnapshot.redactedNote, forKey: .note)
        }
    }
}

enum UsageAccountSelection {
    static func identity(
        tokenAccount: ProviderTokenAccount?,
        codexAccount: CodexVisibleAccount?,
        grokAccount: GrokHomeCLIAccount?,
        claudeIdentity: ProviderAccountIdentity? = nil) -> ProviderAccountIdentity?
    {
        if let tokenAccount {
            return ProviderAccountIdentity(source: "token", opaqueID: tokenAccount.id.uuidString.lowercased())
        }
        if let codexAccount {
            switch codexAccount.selectionSource {
            case .profileHome:
                return nil
            case .managedAccount, .liveSystem:
                if let stored = codexAccount.storedAccountID {
                    return ProviderAccountIdentity(
                        source: AccountSourceKind.codexManaged.rawValue,
                        opaqueID: stored.uuidString.lowercased())
                }
                if case .liveSystem = codexAccount.selectionSource {
                    return ProviderAccountIdentity(
                        source: AccountSourceKind.codexSystem.rawValue,
                        opaqueID: "live")
                }
                return nil
            }
        }
        if let grokAccount {
            return ProviderAccountIdentity(source: "grok-home", opaqueID: grokAccount.id)
        }
        return claudeIdentity
    }

    static func mapping(
        provider: UsageProvider,
        identity: ProviderAccountIdentity?,
        mappings: [AccountMapping]) -> AccountMapping?
    {
        guard let identity,
              let accountProvider = AccountProvider(rawValue: provider.rawValue),
              let ref = AccountObservationMapper.reference(provider: accountProvider, identity: identity)
        else { return nil }
        return mappings.first { candidate in
            candidate.ref == ref && (candidate.status != nil || candidate.expiresAt != nil || candidate.note != nil)
        }
    }

    static func payload(
        provider: UsageProvider,
        identity: ProviderAccountIdentity?,
        mappings: [AccountMapping]) -> UsageAccountAnnotationPayload?
    {
        self.mapping(provider: provider, identity: identity, mappings: mappings).map(UsageAccountAnnotationPayload.init)
    }

    static func appending(_ text: String, mapping: AccountMapping?) -> String {
        guard let mapping,
              let line = AccountAnnotationText.line(
                  status: mapping.status, expiresAt: mapping.expiresAt, note: mapping.note)
        else { return text }
        return text + "\n" + line
    }
}

extension CodexBarCLI {
    static func accountMappings(in config: CodexBarConfig) -> [AccountMapping] {
        guard let data = try? config.encodedData(),
              let loaded = try? AgentBarConfigLoader.decode(data) else { return [] }
        return loaded.config.accounts
    }

    static func usageAccountOutput(
        provider: UsageProvider,
        tokenAccount: ProviderTokenAccount? = nil,
        codexAccount: CodexVisibleAccount? = nil,
        grokAccount: GrokHomeCLIAccount? = nil,
        claudeIdentity: ProviderAccountIdentity? = nil,
        mappings: [AccountMapping],
        usage: UsageSnapshot? = nil,
        credits: CreditsSnapshot? = nil,
        status: ProviderStatusPayload?,
        error: String? = nil,
        format: OutputFormat) -> UsageCommandOutput
    {
        let identity = UsageAccountSelection.identity(
            tokenAccount: tokenAccount,
            codexAccount: codexAccount,
            grokAccount: grokAccount,
            claudeIdentity: claudeIdentity)
        let annotation = UsageAccountSelection.mapping(provider: provider, identity: identity, mappings: mappings)
        var output = UsageCommandOutput()
        if let error {
            output.exitCode = .failure
            guard format == .json else { return output }
            output.payload.append(self.annotatedPayload(
                self.usagePayload(
                    provider: provider,
                    status: status,
                    usage: nil,
                    source: "auto",
                    error: self.usageAccountError(error)),
                annotation: annotation))
            return output
        }
        guard let usage else { return output }
        switch format {
        case .text:
            let rendered = CLIRenderer.renderText(
                provider: provider,
                snapshot: usage,
                credits: nil,
                context: RenderContext(
                    header: self.makeHeader(provider: provider, version: nil, source: "auto"),
                    status: status,
                    useColor: false,
                    resetStyle: .absolute))
            output.sections.append(UsageAccountSelection.appending(rendered, mapping: annotation))
        case .json:
            output.payload.append(self.annotatedPayload(
                self.usagePayload(provider: provider, status: status, usage: usage, source: "auto", error: nil),
                annotation: annotation))
        }
        for index in output.payload.indices {
            output.payload[index].floorObservation = AccountObservationMapper.map(
                provider: provider,
                identity: identity,
                snapshot: provider == .codex ? CodexExtraUsageCost.attaching(to: usage, credits: credits) : usage)
        }
        return output
    }

    private static func usageAccountError(_ message: String) -> NSError {
        NSError(domain: "CodexBarCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func usagePayload(
        provider: UsageProvider,
        status: ProviderStatusPayload?,
        usage: UsageSnapshot?,
        source: String,
        error: Error?) -> ProviderPayload
    {
        ProviderPayload(
            provider: provider,
            account: nil,
            version: nil,
            source: source,
            status: status,
            usage: usage,
            credits: nil,
            antigravityPlanInfo: nil,
            openaiDashboard: nil,
            error: error.map { self.makeErrorPayload($0, kind: .provider) })
    }

    private static func annotatedPayload(
        _ payload: ProviderPayload,
        annotation: AccountMapping?) -> ProviderPayload
    {
        var payload = payload
        payload.accountAnnotations = annotation.map(UsageAccountAnnotationPayload.init)
        return payload
    }
}

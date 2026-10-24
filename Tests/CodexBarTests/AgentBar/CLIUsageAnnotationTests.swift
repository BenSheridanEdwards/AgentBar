import AgentBarKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

/// Legacy `agentbar usage` keeps provider status and quota, and nests account annotations by typed identity.
struct CLIUsageAnnotationTests {
    @Test
    func `exact identities attach their own annotation and withhold the note from JSON`() throws {
        let managed = try #require(UUID(uuidString: "6F0C2A1E-0000-4000-8000-00000000000A"))
        let other = try #require(UUID(uuidString: "6F0C2A1E-0000-4000-8000-00000000000B"))
        let email = "same.person@example.test"
        let mappings = [
            Self.mapping(
                "codex-a",
                provider: .codex,
                source: .codexManaged,
                id: managed.uuidString,
                note: "alpha note"),
            Self.mapping("codex-b", provider: .codex, source: .codexManaged, id: other.uuidString, note: "beta note"),
        ]
        let alpha = Self.output(
            provider: .codex,
            codexAccount: Self.codex(email: email, label: "Shared", id: managed, source: .managedAccount(id: managed)),
            mappings: mappings,
            format: .json)
        let beta = Self.output(
            provider: .codex,
            codexAccount: Self.codex(email: email, label: "Shared", id: other, source: .managedAccount(id: other)),
            mappings: mappings,
            format: .text)
        let alphaJSON = try Self.json(alpha)
        let annotations = try #require(alphaJSON["accountAnnotations"] as? [String: Any])
        #expect(alpha.exitCode == .success)
        #expect(annotations["accountKey"] as? String == "codex-a")
        #expect(annotations["note"] as? String == "[redacted]")
        #expect(annotations["status"] is NSNull)
        #expect(alphaJSON["status"] != nil)
        #expect((alphaJSON["usage"] as? [String: Any])?["primary"] != nil)
        let encoded = try #require(CodexBarCLI.encodeJSON([Self.payload(alpha)], pretty: false))
        #expect(!encoded.contains("alpha note"))
        #expect(!encoded.contains(email))
        #expect(beta.sections.joined().contains("note beta note"))
        #expect(!beta.sections.joined().contains("alpha note"))
        #expect(beta.sections.joined().contains("Status: Operational"))
    }

    @Test
    func `the same label or opaque id does not cross accounts or providers`() throws {
        let shared = try #require(UUID(uuidString: "B1D90000-0000-4000-8000-0000000000C1"))
        let codexToken = Self.token(shared, label: "Shared Label")
        let claudeToken = Self.token(shared, label: "Shared Label")
        let mappings = [
            Self.mapping(
                "codex-token", provider: .codex, source: .tokenAccount, id: shared.uuidString, note: "codex side"),
            Self.mapping(
                "claude-token", provider: .claude, source: .tokenAccount, id: shared.uuidString, note: "claude side"),
        ]
        let codex = Self.output(provider: .codex, tokenAccount: codexToken, mappings: mappings, format: .text)
        let claude = Self.output(provider: .claude, tokenAccount: claudeToken, mappings: mappings, format: .json)
        #expect(codex.sections.joined().contains("note codex side"))
        #expect(!codex.sections.joined().contains("claude side"))
        let annotations = try #require(Self.json(claude)["accountAnnotations"] as? [String: Any])
        #expect(annotations["accountKey"] as? String == "claude-token")
        #expect(annotations["note"] as? String == "[redacted]")
        let unlabeled = Self.token(UUID(), label: "Shared Label")
        let missed = Self.output(provider: .codex, tokenAccount: unlabeled, mappings: mappings, format: .json)
        #expect(try Self.json(missed)["accountAnnotations"] == nil)
    }

    @Test
    func `profile homes and unresolved identities stay unannotated`() throws {
        let managed = try #require(UUID(uuidString: "6F0C2A1E-0000-4000-8000-00000000000A"))
        let mappings = [
            Self.mapping(
                "codex-a",
                provider: .codex,
                source: .codexManaged,
                id: managed.uuidString,
                note: "alpha note"),
            Self.mapping("codex-live", provider: .codex, source: .codexSystem, id: "live", status: .disabled),
        ]
        let profile = Self.codex(
            email: "same.person@example.test",
            label: "Shared",
            id: managed,
            source: .profileHome(path: "/tmp/fixture-profile"))
        let profileOutput = Self.output(provider: .codex, codexAccount: profile, mappings: mappings, format: .json)
        #expect(try Self.json(profileOutput)["accountAnnotations"] == nil)
        let unresolved = Self.output(provider: .codex, mappings: mappings, format: .json)
        #expect(try Self.json(unresolved)["accountAnnotations"] == nil)
        #expect(unresolved.sections.isEmpty)
    }

    @Test
    func `live system and stored identities stay distinct`() throws {
        let stored = try #require(UUID(uuidString: "6F0C2A1E-0000-4000-8000-00000000000A"))
        let mappings = [
            Self.mapping(
                "codex-a",
                provider: .codex,
                source: .codexManaged,
                id: stored.uuidString,
                note: "stored note"),
            Self.mapping("codex-live", provider: .codex, source: .codexSystem, id: "live", note: "live note"),
        ]
        let live = Self.output(
            provider: .codex,
            codexAccount: Self.codex(email: "live@example.test", label: "Live", id: nil, source: .liveSystem),
            mappings: mappings,
            format: .text)
        let promoted = Self.output(
            provider: .codex,
            codexAccount: Self.codex(email: "live@example.test", label: "Live", id: stored, source: .liveSystem),
            mappings: mappings,
            format: .text)
        #expect(live.sections.joined().contains("note live note"))
        #expect(!live.sections.joined().contains("stored note"))
        #expect(promoted.sections.joined().contains("note stored note"))
        #expect(!promoted.sections.joined().contains("live note"))
    }

    @Test
    func `grok and claude identities do not borrow another account with the same email`() throws {
        let mappings = [
            Self.mapping("grok-live", provider: .grok, source: .grokSystem, id: "live", note: "grok live"),
            Self.mapping("grok-copy", provider: .grok, source: .grokManaged, id: "home-2", note: "grok copy"),
            Self.mapping("claude-1", provider: .claude, source: .claudeSwap, id: "1", status: .exhausted),
        ]
        let system = Self.output(
            provider: .grok,
            grokAccount: GrokHomeCLIAccount(
                id: GrokHomeCLIAccount.systemID,
                email: "same.person@example.test",
                userID: nil,
                homePath: "/tmp/fixture-grok",
                active: true),
            mappings: mappings,
            format: .text)
        let copy = Self.output(
            provider: .grok,
            grokAccount: GrokHomeCLIAccount(
                id: "home-2",
                email: "same.person@example.test",
                userID: nil,
                homePath: "/tmp/fixture-grok-2",
                active: false),
            mappings: mappings,
            format: .json)
        #expect(system.sections.joined().contains("note grok live"))
        #expect(!system.sections.joined().contains("grok copy"))
        let annotations = try #require(Self.json(copy)["accountAnnotations"] as? [String: Any])
        #expect(annotations["accountKey"] as? String == "grok-copy")
        let claude = Self.output(
            provider: .claude,
            claudeIdentity: ProviderAccountIdentity(source: "claude-swap", opaqueID: "1"),
            mappings: mappings,
            format: .json)
        let claudeAnnotations = try #require(Self.json(claude)["accountAnnotations"] as? [String: Any])
        #expect(claudeAnnotations["accountKey"] as? String == "claude-1")
        #expect(claudeAnnotations["status"] as? String == "exhausted")
        #expect(claudeAnnotations["note"] is NSNull)
        #expect(try Self.json(claude)["status"] != nil)
    }

    @Test
    func `account failures keep annotations quota and provider status without another fetch`() throws {
        let managed = try #require(UUID(uuidString: "6F0C2A1E-0000-4000-8000-00000000000A"))
        let mappings = [
            Self.mapping(
                "codex-a",
                provider: .codex,
                source: .codexManaged,
                id: managed.uuidString,
                status: .active,
                expires: "2026-10-24",
                note: "weekend rotation"),
        ]
        let account = Self.codex(
            email: "person@example.test",
            label: "Codex",
            id: managed,
            source: .managedAccount(id: managed))
        let success = Self.output(provider: .codex, codexAccount: account, mappings: mappings, format: .json)
        let failure = Self.output(
            provider: .codex,
            codexAccount: account,
            mappings: mappings,
            usage: nil,
            error: "provider quota request failed",
            format: .json)
        let successJSON = try Self.json(success)
        let primary = try #require((successJSON["usage"] as? [String: Any])?["primary"] as? [String: Any])
        #expect(primary["usedPercent"] as? Double == 12)
        let annotations = try #require(successJSON["accountAnnotations"] as? [String: Any])
        #expect(annotations["expiresAt"] as? String == "2026-10-25T00:00:00Z")
        #expect(annotations["status"] as? String == "active")
        #expect(annotations["note"] as? String == "[redacted]")
        #expect((successJSON["status"] as? [String: Any])?["description"] as? String == "All systems go")
        let failureJSON = try Self.json(failure)
        #expect(failure.exitCode == .failure)
        #expect((failureJSON["error"] as? [String: Any])?["message"] as? String == "provider quota request failed")
        #expect((failureJSON["accountAnnotations"] as? [String: Any])?["note"] as? String == "[redacted]")
        #expect((failureJSON["status"] as? [String: Any])?["description"] as? String == "All systems go")
        #expect(failureJSON["usage"] == nil)
        let text = Self.output(provider: .codex, codexAccount: account, mappings: mappings, format: .text)
        let rendered = text.sections.joined()
        #expect(rendered.contains("weekend rotation"))
        #expect(rendered.contains("expires 2026-10-25T00:00:00Z"))
        #expect(rendered.contains("status active"))
        #expect(rendered.contains("Status: Operational"))
        var combined = failure
        combined.merge(success)
        #expect(combined.exitCode == .failure)
        #expect(combined.payload.count == 2)
    }

    private static func output(
        provider: UsageProvider,
        tokenAccount: ProviderTokenAccount? = nil,
        codexAccount: CodexVisibleAccount? = nil,
        grokAccount: GrokHomeCLIAccount? = nil,
        claudeIdentity: ProviderAccountIdentity? = nil,
        mappings: [AccountMapping],
        usage: UsageSnapshot? = Self.snapshot(),
        error: String? = nil,
        format: OutputFormat) -> UsageCommandOutput
    {
        CodexBarCLI.usageAccountOutput(
            provider: provider,
            tokenAccount: tokenAccount,
            codexAccount: codexAccount,
            grokAccount: grokAccount,
            claudeIdentity: claudeIdentity,
            mappings: mappings,
            usage: usage,
            status: ProviderStatusPayload(
                indicator: .none,
                description: "All systems go",
                updatedAt: nil,
                url: "https://status.example.test"),
            error: error,
            format: format)
    }

    private static func payload(_ output: UsageCommandOutput) -> ProviderPayload {
        output.payload[0]
    }

    private static func json(_ output: UsageCommandOutput) throws -> [String: Any] {
        let encoded = try #require(CodexBarCLI.encodeJSON(output.payload, pretty: false))
        let rows = try #require(
            JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [[String: Any]])
        return try #require(rows.first)
    }

    private static func mapping(
        _ key: String,
        provider: AccountProvider,
        source: AccountSourceKind,
        id: String,
        status: AccountStatus? = nil,
        expires: String? = nil,
        note: String? = nil) -> AccountMapping
    {
        AccountMapping(
            accountKey: AccountKey(rawValue: key)!,
            provider: provider,
            label: "Shared Label",
            source: AccountSourceRef(kind: source, id: id),
            status: status,
            expiresAt: expires.flatMap { try? AccountExpiry(parsing: $0) },
            note: note)
    }

    private static func token(_ id: UUID, label: String) -> ProviderTokenAccount {
        ProviderTokenAccount(id: id, label: label, token: "fixture-token", addedAt: 0, lastUsed: nil)
    }

    private static func codex(
        email: String,
        label: String,
        id: UUID?,
        source: CodexActiveSource) -> CodexVisibleAccount
    {
        CodexVisibleAccount(
            id: id?.uuidString ?? "live",
            email: email,
            workspaceLabel: label,
            storedAccountID: id,
            selectionSource: source,
            isActive: true,
            isLive: true,
            canReauthenticate: false,
            canRemove: false)
    }

    private static func snapshot() -> UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(usedPercent: 12, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date(timeIntervalSince1970: 1_792_842_000))
    }
}

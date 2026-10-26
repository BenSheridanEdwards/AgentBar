import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation

enum AccountsCommandError: Error, LocalizedError, Equatable {
    case invalidArguments
    case invalidAccount
    case duplicateMapping

    var errorDescription: String? {
        switch self {
        case .invalidArguments: "Invalid Agent Bar accounts arguments. See agentbar accounts --help."
        case .invalidAccount: "Invalid or ambiguous account ID. Use an account ID from agentbar accounts list."
        case .duplicateMapping: "That account ID is already mapped to another key."
        }
    }
}

struct AccountsCommandRequest: Sendable {
    let command: String
    let role: AgentRole?
    let agentID: AgentID?
    let current: AccountKey?
    let provider: AccountProvider?
    let cached: Bool
    let apply: Bool
    let key: AccountKey?
    let account: String?
    let label: String?

    var permitsClaudeTokenProbe: Bool {
        self.command == "status" && !self.cached
    }

    init(path: [String], values: ParsedValues) throws {
        guard path.count == 2, path[0] == "accounts",
              ["list", "status", "chain", "recommend", "map"].contains(path[1]), values.positional.isEmpty
        else { throw AccountsCommandError.invalidArguments }
        self.command = path[1]
        self.role = try Self.option("role", values: values, parse: AgentRole.init(rawValue:))
        self.agentID = try Self.option("agent", values: values, parse: AgentID.init(rawValue:))
        self.current = try Self.option("current", values: values, parse: AccountKey.init(rawValue:))
        self.provider = try Self.option("provider", values: values, parse: AccountProvider.init(rawValue:))
        self.key = try Self.option("key", values: values, parse: AccountKey.init(rawValue:))
        self.account = values.options["account"]?.last
        self.label = values.options["label"]?.last
        self.cached = values.flags.contains("cached")
        self.apply = values.flags.contains("apply")
        try self.validate(values: values)
    }

    private func validate(values: ParsedValues) throws {
        if let format = values.options["format"]?.last, OutputFormat(argument: format) == nil {
            throw AccountsCommandError.invalidArguments
        }
        guard self.current == nil || self.command == "recommend",
              self.provider == nil || ["list", "status"].contains(self.command),
              self.agentID == nil || ["status", "recommend"].contains(self.command),
              self.role == nil || ["status", "chain", "recommend"].contains(self.command)
        else { throw AccountsCommandError.invalidArguments }
        if self.command == "map", self.key == nil || self.account == nil {
            throw AccountsCommandError.invalidArguments
        }
        if let label, label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        {
            throw AccountsCommandError.invalidArguments
        }
    }

    private static func option<T>(
        _ name: String, values: ParsedValues, parse: (String) -> T?) throws -> T?
    {
        guard let raw = values.options[name]?.last else { return nil }
        guard let value = parse(raw) else { throw AccountsCommandError.invalidArguments }
        return value
    }

    func mapping(in file: AgentBarConfigFile) throws -> AccountMapping {
        let ref = try self.accountRef(configURL: file.url)
        let loaded = try file.load()
        guard !loaded.issues.contains(where: { $0.path.hasPrefix("accounts") }) else {
            throw AccountsCommandError.invalidAccount
        }
        return try self.mapping(ref: ref, accounts: loaded.config.accounts)
    }

    func apply(_ mapping: AccountMapping, to file: AgentBarConfigFile) throws {
        try file.update { values in
            do {
                // Re-read under the shared writer lock. A nil label keeps the latest alias.
                values["accounts"] = try AccountConfigEditor.mapAccount(
                    in: values["accounts"],
                    key: mapping.accountKey,
                    provider: mapping.provider,
                    source: mapping.source,
                    label: self.label)
            } catch let error as AccountConfigEditError {
                throw Self.editError(error)
            }
        }
    }

    private func mapping(ref: AccountRef, accounts: [AccountMapping]) throws -> AccountMapping {
        guard let key else { throw AccountsCommandError.invalidArguments }
        guard !accounts.contains(where: { $0.ref == ref && $0.accountKey != key }) else {
            throw AccountsCommandError.duplicateMapping
        }
        let previous = accounts.first { $0.accountKey == key }
        let sameSource = previous?.ref == ref
        return AccountMapping(
            accountKey: key,
            provider: ref.provider,
            label: self.label ?? previous?.label ?? key.rawValue,
            source: AccountSourceRef(kind: ref.source, id: ref.opaqueID),
            credentialRef: sameSource ? previous?.credentialRef : nil,
            // Provider-specific by design: Claude account edits preserve the email used to bind the native Claude Code
            // login.
            email: ref.provider == .claude ? previous?.email : nil,
            status: previous?.status,
            expiresAt: previous?.expiresAt,
            note: previous?.note)
    }

    private static func editError(_ error: AccountConfigEditError) -> AccountsCommandError {
        switch error {
        case .duplicateSource: .duplicateMapping
        case .missingAccount, .duplicateAccount, .malformedAccounts, .invalidAnnotation: .invalidAccount
        }
    }

    private func accountRef(configURL: URL) throws -> AccountRef {
        guard let account, let separator = account.firstIndex(of: ":"),
              let source = AccountSourceKind(rawValue: String(account[..<separator]))
        else { throw AccountsCommandError.invalidAccount }
        let id = String(account[account.index(after: separator)...])
        guard Self.validID(id, source: source) else { throw AccountsCommandError.invalidAccount }
        let providers: [AccountProvider]
        if source == .tokenAccount {
            let config = try CodexBarConfigStore(fileURL: configURL).load()
            providers = config?.providers.compactMap { entry in
                guard entry.tokenAccounts?.accounts.contains(where: { $0.id == UUID(uuidString: id) }) == true else {
                    return nil
                }
                return AccountProvider(rawValue: entry.id.rawValue)
            } ?? []
        } else {
            providers = AccountProvider.allCases.filter { source.supports($0) }
        }
        guard providers.count == 1, let provider = providers.first else { throw AccountsCommandError.invalidAccount }
        return AccountRef(provider: provider, source: source, opaqueID: id)
    }

    private static func validID(_ id: String, source: AccountSourceKind) -> Bool {
        switch source {
        case .codexManaged, .grokManaged, .tokenAccount: UUID(uuidString: id) != nil
        case .claudeCode: !id.isEmpty && id.utf8.count <= 128 && !id.contains(":")
        case .claudeSwap: Int(id).map { $0 > 0 && String($0) == id } ?? false
        case .codexSystem, .grokSystem: id == "live"
        case .opencodegoAmbient: id == "default"
        }
    }
}

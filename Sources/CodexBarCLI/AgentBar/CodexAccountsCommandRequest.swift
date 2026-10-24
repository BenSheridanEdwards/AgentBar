import CodexBarCore
import Commander
import Foundation

enum CodexAccountsCommandError: Error, Equatable, LocalizedError {
    case invalidArguments
    case confirmationRequired
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .invalidArguments:
            "Invalid Agent Bar codex-accounts arguments. See agentbar codex-accounts --help."
        case .confirmationRequired:
            "Confirm removal with --confirm."
        case .encodingFailed:
            "Agent Bar could not encode the account result."
        }
    }
}

struct CodexAccountsCommandRequest: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case list
        case add(label: String?)
        case promote(selector: String)
        case remove(selector: String)
    }

    let action: Action

    init(path: [String], values: ParsedValues) throws {
        guard path.count == 2, path.first == "codex-accounts" else {
            throw CodexAccountsCommandError.invalidArguments
        }
        switch path[1] {
        case "list":
            try Self.rejectExtras(values)
            self.action = .list
        case "add":
            try Self.rejectPositionals(values)
            self.action = try .add(label: Self.validatedLabel(values))
        case "promote":
            try Self.rejectLabel(values)
            self.action = try .promote(selector: Self.selector(values))
        case "remove":
            try Self.rejectLabel(values)
            guard values.flags.contains("confirm") else { throw CodexAccountsCommandError.confirmationRequired }
            self.action = try .remove(selector: Self.selector(values))
        default:
            throw CodexAccountsCommandError.invalidArguments
        }
    }

    private static func rejectExtras(_ values: ParsedValues) throws {
        try self.rejectPositionals(values)
        try self.rejectLabel(values)
    }

    private static func rejectPositionals(_ values: ParsedValues) throws {
        guard values.positional.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw CodexAccountsCommandError.invalidArguments
        }
    }

    private static func rejectLabel(_ values: ParsedValues) throws {
        guard values.options["label"] == nil else { throw CodexAccountsCommandError.invalidArguments }
    }

    private static func validatedLabel(_ values: ParsedValues) throws -> String? {
        guard let labels = values.options["label"] else { return nil }
        guard labels.count == 1, let raw = labels.first else { throw CodexAccountsCommandError.invalidArguments }
        return try ManagedCodexAccount.validatedLabel(raw)
    }

    private static func selector(_ values: ParsedValues) throws -> String {
        let selectors = values.positional.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard selectors.count == 1, let selector = selectors.first else {
            throw CodexAccountCLIError.missingSelector
        }
        return selector
    }
}

import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

private enum AnnotateCommandError: Error {
    case invalid
    case edit(AccountConfigEditError)
    case busy
    case unreadable
}

private struct AccountsAnnotateRequest: Sendable {
    let key: AccountKey
    let patch: AccountAnnotationPatch
    let apply: Bool

    init(path: [String], values: ParsedValues) throws {
        guard path == ["accounts", "annotate"], values.positional.isEmpty else {
            throw AnnotateCommandError.invalid
        }
        guard values.options.values.allSatisfy({ $0.count < 2 }) else { throw AnnotateCommandError.invalid }
        if let format = values.options["format"]?.last, OutputFormat(argument: format) == nil {
            throw AnnotateCommandError.invalid
        }
        guard let rawKey = values.options["key"]?.last, let key = AccountKey(rawValue: rawKey) else {
            throw AnnotateCommandError.invalid
        }
        let status = try Self.status(values)
        let expiresAt = try Self.expiry(values)
        let note = try Self.note(values)
        guard status != nil || expiresAt != .unchanged || note != .unchanged else {
            throw AnnotateCommandError.invalid
        }
        self.key = key
        self.patch = AccountAnnotationPatch(status: status, expiresAt: expiresAt, note: note)
        self.apply = values.flags.contains("apply")
    }

    private static func status(_ values: ParsedValues) throws -> AccountStatus? {
        guard let raw = values.options["status"]?.last else { return nil }
        guard let status = AccountStatus(rawValue: raw) else { throw AnnotateCommandError.invalid }
        return status
    }

    private static func expiry(_ values: ParsedValues) throws -> AccountFieldEdit<AccountExpiry> {
        let raw = values.options["expires"]?.last
        let clear = values.flags.contains("clearExpires")
        if clear, raw != nil { throw AnnotateCommandError.invalid }
        if clear { return .clear }
        guard let raw else { return .unchanged }
        do { return try .set(AccountExpiry(parsing: raw)) } catch { throw AnnotateCommandError.invalid }
    }

    private static func note(_ values: ParsedValues) throws -> AccountFieldEdit<String> {
        let raw = values.options["note"]?.last
        let clear = values.flags.contains("clearNote")
        if clear, raw != nil { throw AnnotateCommandError.invalid }
        if clear { return .clear }
        guard let raw else { return .unchanged }
        guard case let .success(note) = AccountNote.normalize(raw) else { throw AnnotateCommandError.invalid }
        return .set(note)
    }
}

struct AccountsAnnotateOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Option(name: .long("key"), help: "Exact account key")
    var key: String?
    @Option(name: .long("status"), help: "active | exhausted | disabled")
    var status: String?
    @Option(
        name: .long("expires"),
        help: "Expiry date through the end of that UTC day, or an ISO-8601 timestamp.")
    var expires: String?
    @Option(
        name: .long("note"),
        help: """
        Private local note. Annotate JSON reports [redacted]; \
        list, status, the HTTP API and MCP show the note after identity redaction.
        """)
    var note: String?
    @Flag(name: .long("clear-expires"), help: "Remove the account expiry")
    var clearExpires: Bool = false
    @Flag(name: .long("clear-note"), help: "Remove the private note")
    var clearNote: Bool = false
    @Flag(name: .long("apply"), help: "Save annotations; otherwise preview only.")
    var apply: Bool = false
}

extension CodexBarCLI {
    static func runAccountsAnnotate(path: [String], values: ParsedValues) async {
        let output = CLIOutputPreferences.from(values: values)
        let result = self.accountsAnnotateResult(path: path, values: values, output: output) {
            // Resolve the config path only after the request is valid, and never load a usage source.
            AgentBarConfigFile(url: CodexBarConfigStore.defaultURL())
        }
        if !result.stdout.isEmpty { print(result.stdout) }
        if !result.stderr.isEmpty { self.writeStderr(result.stderr + "\n") }
        if result.exitCode != 0 { self.platformExit(result.exitCode) }
    }

    static func accountsAnnotateResult(
        path: [String],
        values: ParsedValues,
        file: AgentBarConfigFile,
        output: CLIOutputPreferences) -> AccountManagementErrorOutput
    {
        self.accountsAnnotateResult(path: path, values: values, output: output) { file }
    }

    private static func accountsAnnotateResult(
        path: [String],
        values: ParsedValues,
        output: CLIOutputPreferences,
        file: () -> AgentBarConfigFile) -> AccountManagementErrorOutput
    {
        do {
            let request = try AccountsAnnotateRequest(path: path, values: values)
            let change = try self.change(for: request, file: file())
            return try self.rendered(change, patch: request.patch, output: output)
        } catch let error as AnnotateCommandError {
            return self.annotateFailure(error, output: output)
        } catch {
            return self.annotateFailure(.unreadable, output: output)
        }
    }

    private static func change(
        for request: AccountsAnnotateRequest, file: AgentBarConfigFile) throws -> AccountAnnotationChange
    {
        let preview = try self.editing { try file.previewAnnotations(key: request.key, patch: request.patch) }
        guard request.apply else { return preview }
        // updateRawJSON waits on config.json.lock. Probe it first so a held lock exits 75.
        guard !self.configLockIsBusy(at: file.url) else { throw AnnotateCommandError.busy }
        return try self.editing { try file.applyAnnotations(key: request.key, patch: request.patch) }
    }

    private static func editing(
        _ body: () throws -> AccountAnnotationChange) throws -> AccountAnnotationChange
    {
        do { return try body() } catch let error as AccountConfigEditError {
            throw AnnotateCommandError.edit(error)
        } catch let error as POSIXError where error.code == .EAGAIN || error.code.rawValue == EWOULDBLOCK {
            throw AnnotateCommandError.busy
        } catch {
            throw AnnotateCommandError.unreadable
        }
    }

    /// Non-blocking check of the same lock file the config writer opens. A free lock is released
    /// before the writer acquires it. Opening a missing lock does not create one.
    private static func configLockIsBusy(at url: URL) -> Bool {
        let descriptor = open(
            url.appendingPathExtension("lock").path,
            O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            return errno == EWOULDBLOCK || errno == EAGAIN
        }
        _ = flock(descriptor, LOCK_UN)
        return false
    }

    private static func rendered(
        _ change: AccountAnnotationChange,
        patch: AccountAnnotationPatch,
        output: CLIOutputPreferences) throws -> AccountManagementErrorOutput
    {
        guard output.usesJSONOutput else {
            return AccountManagementErrorOutput(
                stdout: self.annotateText(change, patch: patch),
                stderr: "",
                exitCode: 0)
        }
        do {
            let data = try AgentBarJSON.encodeRedacted(change, pretty: output.pretty)
            guard let json = String(bytes: data, encoding: .utf8) else { throw AnnotateCommandError.unreadable }
            return AccountManagementErrorOutput(stdout: json, stderr: "", exitCode: 0)
        } catch {
            throw AnnotateCommandError.unreadable
        }
    }

    private static func annotateText(_ change: AccountAnnotationChange, patch: AccountAnnotationPatch) -> String {
        let verb = change.applied ? "Annotated" : "Would annotate"
        var parts: [String] = []
        if let status = patch.status { parts.append("status \(status.rawValue)") }
        switch patch.expiresAt {
        case .unchanged: break
        case .clear: parts.append("expires cleared")
        case let .set(expiry): parts.append("expires \(expiry.wireText)")
        }
        switch patch.note {
        case .unchanged: break
        case .clear: parts.append("note cleared")
        case let .set(note): parts.append("note \(note)")
        }
        return "\(verb) \(change.accountKey.rawValue): \(parts.joined(separator: "; "))"
    }

    private static func annotateFailure(
        _ error: AnnotateCommandError, output: CLIOutputPreferences) -> AccountManagementErrorOutput
    {
        let code: ExitCode
        let message: String
        let kind: CLIErrorKind
        switch error {
        case .invalid:
            code = .usage
            message = "Invalid Agent Bar accounts arguments. See agentbar accounts --help."
            kind = .args
        case let .edit(edit):
            switch edit {
            case .missingAccount, .duplicateAccount, .invalidAnnotation:
                code = .usage
                kind = .args
            case .malformedAccounts, .duplicateSource:
                code = .unavailable
                kind = .runtime
            }
            message = edit.errorDescription ?? "Invalid account annotation."
        case .busy:
            code = .temporaryFailure
            message = "Agent Bar configuration is busy; retry shortly."
            kind = .runtime
        case .unreadable:
            code = .unavailable
            message = "Agent Bar configuration is unreadable."
            kind = .runtime
        }
        return self.accountManagementError(code: code, message: message, output: output, kind: kind)
    }
}

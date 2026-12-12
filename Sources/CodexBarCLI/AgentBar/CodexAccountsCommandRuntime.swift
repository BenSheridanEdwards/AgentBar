import CodexBarCore
import Commander
import Foundation

struct CodexAccountsCommandResult: Sendable {
    var stdout: String
    var stderr: String
    var exitCode: Int32
}

@MainActor
struct CodexAccountsCommandRuntime {
    var store: any ManagedCodexAccountStoring
    var service: ManagedCodexAccountService
    var liveHome: URL
    var authReader: any CodexAuthMaterialReading
    var promotion: CodexAccountPromotionTransaction?
}

struct CLIAuthenticatedWorkspaceSelector: ManagedCodexWorkspaceSelecting {
    @MainActor
    func selectWorkspace(
        email _: String,
        currentWorkspaceID: String?,
        workspaces: [CodexOpenAIWorkspaceIdentity]) async -> CodexOpenAIWorkspaceIdentity?
    {
        guard let wanted = currentWorkspaceID.map(CodexOpenAIWorkspaceIdentity.normalizeWorkspaceAccountID) else {
            return nil
        }
        let matches = workspaces.filter { $0.workspaceAccountID == wanted }
        return matches.count == 1 ? matches.first : nil
    }
}

private struct CodexAccountsFailure: Sendable {
    var code: ExitCode
    var message: String
    var kind: CLIErrorKind
}

struct CodexAccountsExecution: Sendable {
    var stdout: String
    var errorText: String
    var exitCode: Int32
}

private struct CodexAccountAddRow: Encodable {
    let id: String
    let email: String
    let label: String?
    let isSystemAccount: Bool

    init(_ account: ManagedCodexAccount) {
        self.id = account.id.uuidString
        self.email = account.email
        self.label = account.label
        self.isSystemAccount = false
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.id, forKey: .id)
        try container.encode(self.email, forKey: .email)
        try container.encode(self.label, forKey: .label)
        try container.encode(self.isSystemAccount, forKey: .isSystemAccount)
    }

    private enum CodingKeys: String, CodingKey {
        case id, email, label, isSystemAccount
    }
}

private struct CodexAccountRemovalRow: Encodable {
    let id: String
    let cleanupWarning: String?

    init(_ receipt: ManagedCodexRemovalReceipt) {
        self.id = receipt.removedAccountID.uuidString
        self.cleanupWarning = receipt.cleanupWarning
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.id, forKey: .id)
        try container.encode(self.cleanupWarning, forKey: .cleanupWarning)
    }

    private enum CodingKeys: String, CodingKey {
        case id, cleanupWarning
    }
}

private struct CodexAccountPromotionReceipt: Encodable {
    let id: String
    let changedSystemAuth: Bool
}

extension CodexBarCLI {
    @MainActor
    static func codexAccountsResult(
        argv: [String],
        makeRuntime: () -> CodexAccountsCommandRuntime) async -> CodexAccountsCommandResult
    {
        let buffer = CLIStderrBuffer()
        return await self.$stderrBuffer.withValue(buffer) {
            let output = CLIOutputPreferences.from(argv: argv)
            let execution: CodexAccountsExecution
            do {
                let resolved = try Program(descriptors: self.commandDescriptors()).resolve(arguments: argv)
                execution = await self.executeCodexAccounts(
                    path: resolved.path,
                    values: resolved.parsedValues,
                    output: output,
                    makeRuntime: makeRuntime)
            } catch {
                execution = self.render(
                    self.failure(for: CodexAccountsCommandError.invalidArguments),
                    output: output)
            }
            return CodexAccountsCommandResult(
                stdout: execution.stdout,
                stderr: buffer.contents + execution.errorText,
                exitCode: execution.exitCode)
        }
    }

    @MainActor
    static func executeCodexAccounts(
        path: [String],
        values: ParsedValues,
        output: CLIOutputPreferences,
        makeRuntime: () -> CodexAccountsCommandRuntime) async -> CodexAccountsExecution
    {
        let request: CodexAccountsCommandRequest
        do {
            request = try CodexAccountsCommandRequest(path: path, values: values)
        } catch {
            return self.render(self.failure(for: error), output: output)
        }
        let runtime = makeRuntime()
        do {
            let stdout = try await self.codexAccountsStdout(request: request, runtime: runtime, output: output)
            return CodexAccountsExecution(stdout: stdout, errorText: "", exitCode: ExitCode.success.rawValue)
        } catch {
            return self.render(self.failure(for: error), output: output)
        }
    }

    @MainActor
    private static func codexAccountsStdout(
        request: CodexAccountsCommandRequest,
        runtime: CodexAccountsCommandRuntime,
        output: CLIOutputPreferences) async throws -> String
    {
        switch request.action {
        case .list:
            try self.listCodexAccounts(runtime: runtime, output: output)
        case let .add(label):
            try await self.addCodexAccount(label: label, runtime: runtime, output: output)
        case let .promote(selector):
            try await self.promoteCodexAccount(selector: selector, runtime: runtime, output: output)
        case let .remove(selector):
            try await self.removeCodexAccount(selector: selector, runtime: runtime, output: output)
        }
    }

    @MainActor
    private static func listCodexAccounts(
        runtime: CodexAccountsCommandRuntime,
        output: CLIOutputPreferences) throws -> String
    {
        let rows = try self.codexAccountRows(
            accounts: runtime.store.loadAccounts().accounts,
            liveHome: runtime.liveHome,
            reader: runtime.authReader)
        if output.usesJSONOutput { return try self.codexAccountsJSON(rows, pretty: output.pretty) }
        return rows.map { "\($0.isSystemAccount ? "*" : " ") \($0.id) \($0.email)" }.joined(separator: "\n")
    }

    @MainActor
    private static func addCodexAccount(
        label: String?,
        runtime: CodexAccountsCommandRuntime,
        output: CLIOutputPreferences) async throws -> String
    {
        let account = try await self.signInCodexAccount(label: label, runtime: runtime)
        if output.usesJSONOutput {
            return try self.codexAccountsJSON([CodexAccountAddRow(account)], pretty: output.pretty)
        }
        guard let alias = account.label else {
            return "Added \(account.id.uuidString) \(account.email)"
        }
        return "Added \(account.id.uuidString) \(account.email) alias \(alias)"
    }

    /// Ctrl-C must cancel this task. `codex login` is in its own process group, so the terminal
    /// signal reaches only agentbar and would otherwise leave credentials in an unregistered home.
    @MainActor
    private static func signInCodexAccount(
        label: String?,
        runtime: CodexAccountsCommandRuntime) async throws -> ManagedCodexAccount
    {
        let task = Task { @MainActor in
            try await runtime.service.authenticateManagedAccount(label: label)
        }
        let monitor = CLITerminationSignalMonitor { _ in task.cancel() }
        defer { monitor.cancel() }
        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch is CancellationError {
            throw ManagedCodexAccountServiceError.loginFailed(
                CLILoginRunner.Result(outcome: .cancelled, output: ""))
        }
    }

    @MainActor
    private static func promoteCodexAccount(
        selector: String,
        runtime: CodexAccountsCommandRuntime,
        output: CLIOutputPreferences) async throws -> String
    {
        guard let promotion = runtime.promotion else { throw CodexAccountsCommandError.encodingFailed }
        let result = try await promotion.promoteManagedAccount { accounts in
            try self.resolveCodexAccount(selector: selector, accounts: accounts).id
        }
        let receipt = CodexAccountPromotionReceipt(
            id: result.targetManagedAccountID.uuidString,
            changedSystemAuth: result.didMutateLiveAuth)
        if output.usesJSONOutput { return try self.codexAccountsJSON(receipt, pretty: output.pretty) }
        let action = result.didMutateLiveAuth ? "Promoted" : "Already system account:"
        return "\(action) \(result.targetManagedAccountID.uuidString). "
            + "Existing Codex processes may retain their current account."
    }

    @MainActor
    private static func removeCodexAccount(
        selector: String,
        runtime: CodexAccountsCommandRuntime,
        output: CLIOutputPreferences) async throws -> String
    {
        let id = try ManagedCodexAccountLock.withLock(at: runtime.store.lockURL) {
            try self.resolveCodexAccount(
                selector: selector,
                accounts: runtime.store.loadAccounts().accounts).id
        }
        let receipt = try await runtime.service.removeManagedAccount(id: id)
        if output.usesJSONOutput {
            return try self.codexAccountsJSON(CodexAccountRemovalRow(receipt), pretty: output.pretty)
        }
        var lines = ["Removed \(receipt.removedAccountID.uuidString)"]
        if let warning = receipt.cleanupWarning { lines.append(warning) }
        return lines.joined(separator: "\n")
    }

    private static func codexAccountsJSON(_ payload: some Encodable, pretty: Bool) throws -> String {
        guard let json = self.encodeJSON(payload, pretty: pretty) else {
            throw CodexAccountsCommandError.encodingFailed
        }
        return json
    }

    private static func render(
        _ failure: CodexAccountsFailure,
        output: CLIOutputPreferences) -> CodexAccountsExecution
    {
        let rendered = self.accountManagementError(
            code: failure.code,
            message: failure.message,
            output: output,
            kind: failure.kind)
        return CodexAccountsExecution(
            stdout: rendered.stdout,
            errorText: rendered.stderr,
            exitCode: rendered.exitCode)
    }

    private static func failure(for error: Error) -> CodexAccountsFailure {
        if let error = error as? CodexAccountsCommandError { return self.failure(for: error) }
        if let error = error as? ManagedCodexAccountLabelError { return self.failure(for: error) }
        if let error = error as? CodexAccountCLIError { return self.failure(for: error) }
        if let error = error as? ManagedCodexAccountServiceError { return self.failure(for: error) }
        if let error = error as? ManagedCodexAccountLockError { return self.failure(for: error) }
        if let error = error as? FileManagedCodexAccountStoreError { return self.failure(for: error) }
        if let error = error as? CodexAccountPromotionError { return self.failure(for: error) }
        return CodexAccountsFailure(code: .failure, message: error.localizedDescription, kind: .runtime)
    }

    private static func failure(for error: CodexAccountsCommandError) -> CodexAccountsFailure {
        let code: ExitCode = error == .encodingFailed ? .failure : .usage
        let kind: CLIErrorKind = error == .encodingFailed ? .runtime : .args
        return CodexAccountsFailure(code: code, message: error.localizedDescription, kind: kind)
    }

    private static func failure(for error: ManagedCodexAccountLabelError) -> CodexAccountsFailure {
        CodexAccountsFailure(code: .usage, message: error.localizedDescription, kind: .args)
    }

    private static func failure(for error: CodexAccountCLIError) -> CodexAccountsFailure {
        switch error {
        case .unsafeHome:
            CodexAccountsFailure(
                code: .failure,
                message: "Agent Bar refused an unsafe managed Codex home.",
                kind: .runtime)
        case .missingSelector, .unknownAccount, .ambiguousAccount:
            CodexAccountsFailure(code: .usage, message: error.localizedDescription, kind: .args)
        }
    }

    private static func failure(for error: ManagedCodexAccountServiceError) -> CodexAccountsFailure {
        switch error {
        case let .loginFailed(result):
            self.failure(for: result.outcome)
        case .savedAccountConflict:
            CodexAccountsFailure(
                code: .failure,
                message: "Agent Bar could not update managed account storage.",
                kind: .runtime)
        case .missingEmail:
            CodexAccountsFailure(
                code: .failure,
                message: "Codex sign-in did not produce an account email.",
                kind: .runtime)
        case .workspaceSelectionCancelled:
            CodexAccountsFailure(
                code: .failure,
                message: "Codex sign-in did not resolve one workspace.",
                kind: .runtime)
        case .unsafeManagedHome:
            CodexAccountsFailure(
                code: .failure,
                message: "Agent Bar refused an unsafe managed Codex home.",
                kind: .runtime)
        }
    }

    private static func failure(for outcome: CLILoginRunner.Result.Outcome) -> CodexAccountsFailure {
        switch outcome {
        case .cancelled:
            CodexAccountsFailure(
                code: .failure,
                message: "Codex sign-in was cancelled; Agent Bar did not add an account.",
                kind: .runtime)
        case .timedOut:
            CodexAccountsFailure(
                code: .timeout,
                message: "Codex sign-in timed out; Agent Bar did not add an account.",
                kind: .runtime)
        case .missingBinary:
            CodexAccountsFailure(
                code: .binaryNotFound,
                message: "Agent Bar could not find an executable Codex CLI.",
                kind: .runtime)
        case .success, .failed, .launchFailed:
            CodexAccountsFailure(
                code: .failure,
                message: "Codex sign-in failed; Agent Bar did not add an account.",
                kind: .runtime)
        }
    }

    private static func failure(for error: ManagedCodexAccountLockError) -> CodexAccountsFailure {
        switch error {
        case .busy:
            CodexAccountsFailure(code: .temporaryFailure, message: error.localizedDescription, kind: .runtime)
        case .unavailable:
            CodexAccountsFailure(
                code: .unavailable,
                message: "Agent Bar could not save the managed Codex account registry.",
                kind: .runtime)
        }
    }

    private static func failure(for error: FileManagedCodexAccountStoreError) -> CodexAccountsFailure {
        switch error {
        case .commitFailed:
            self.registrySaveFailure()
        case .unavailable, .unsupportedVersion:
            self.registryReadFailure()
        }
    }

    private static func registryReadFailure() -> CodexAccountsFailure {
        CodexAccountsFailure(
            code: .unavailable,
            message: "Agent Bar could not read the managed Codex account registry.",
            kind: .runtime)
    }

    private static func registrySaveFailure() -> CodexAccountsFailure {
        CodexAccountsFailure(
            code: .unavailable,
            message: "Agent Bar could not save the managed Codex account registry.",
            kind: .runtime)
    }

    private static func failure(for error: CodexAccountPromotionError) -> CodexAccountsFailure {
        switch error {
        case .targetManagedAccountNotFound:
            CodexAccountsFailure(code: .usage, message: error.localizedDescription, kind: .args)
        case .managedStoreCommitFailed:
            CodexAccountsFailure(code: .unavailable, message: error.localizedDescription, kind: .runtime)
        default:
            CodexAccountsFailure(code: .failure, message: error.localizedDescription, kind: .runtime)
        }
    }
}

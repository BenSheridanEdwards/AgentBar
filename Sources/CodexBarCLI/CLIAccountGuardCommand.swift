import AgentBarKit
import CodexBarCore
import Commander
import Foundation

struct GuardCommandOutput: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

private struct AccountGuardPayload: Encodable {
    let provider: String
    let accountKey: String
    let window = "binding"
    let remainingPercent: Double?
    let minimumRemainingPercent: Double
    let decision: String
    let exitCode: Int32
    let unavailableReason: String?
}

extension CodexBarCLI {
    static func guardAccountKey(
        provider: UsageProvider,
        raw: String?,
        accounts: [AccountMapping]) throws -> AccountKey?
    {
        let keys = accounts.filter { $0.provider.rawValue == provider.rawValue }.map(\.accountKey)
            .sorted { $0.rawValue < $1.rawValue }
        let available = keys.map(\.rawValue).joined(separator: ", ")
        guard let raw else {
            if keys.count > 1 {
                throw CLIArgumentError("guard requires --account for multiple configured accounts: \(available).")
            }
            return nil
        }
        guard let key = AccountKey(rawValue: raw), keys.contains(key) else {
            throw CLIArgumentError("--account must name a configured \(provider.rawValue) account: \(available).")
        }
        return key
    }

    /// Pure production routing: decode the same config extension used by the account service before any fetch.
    static func guardAccountRoute(values: ParsedValues, config: CodexBarConfig) throws -> AccountKey? {
        let provider = try self.guardProvider(rawOverride: values.options["provider"]?.last).get()
        let accountConfig = try AgentBarConfigLoader.decode(config.encodedData()).config
        return try self.guardAccountKey(
            provider: provider, raw: values.options["account"]?.last, accounts: accountConfig.accounts)
    }

    /// Request-level path shared by the CLI and offline tests. Nil retains the legacy single-provider gate.
    static func accountGuardOutput(values: ParsedValues, runtime: AgentBarCLIRuntime) async -> GuardCommandOutput? {
        do {
            let provider = try self.guardProvider(rawOverride: values.options["provider"]?.last).get()
            guard let key = try self.guardAccountRoute(values: values, config: runtime.switchAdapters.config)
            else { return nil }
            let minimum = try self.decodeGuardMinimumRemaining(from: values).get()
            let timeout = try self.guardTimeout(raw: values.options["timeout"]?.last).get()
            let outcome = await self.runGuardFetch(timeout: timeout) {
                do {
                    let usage = try await runtime.service.usage(provider: AccountProvider(rawValue: provider.rawValue))
                    guard let account = usage.accounts.first(where: { $0.accountKey == key })
                    else { return .unavailable(.accountResolution) }
                    if account.reason == .credential { return .unavailable(.accountResolution) }
                    if let reason = account.reason, reason != .claimed, reason != .usageUnknown {
                        return .policyBlocked(account.remainingPercentBinding)
                    }
                    guard let remaining = account.remainingPercentBinding else {
                        return .unavailable(.windowUnavailable)
                    }
                    if account.atOrBelowFloor || account.exhausted { return .policyBlocked(remaining) }
                    return .available(remaining)
                } catch {
                    return .unavailable(.fetchFailed)
                }
            }
            if case .unavailable(.timeout) = outcome {
                TTYCommandRunner.terminateActiveProcessesForAppShutdown()
            }
            let evaluation = self.evaluateGuard(
                outcome: outcome, minimumRemainingPercent: minimum, failOpen: values.flags.contains("failOpen"))
            let payload = AccountGuardPayload(
                provider: provider.rawValue,
                accountKey: key.rawValue,
                remainingPercent: evaluation.remainingPercent,
                minimumRemainingPercent: minimum,
                decision: evaluation.decision.rawValue,
                exitCode: evaluation.exitCode,
                unavailableReason: evaluation.unavailableReason?.rawValue)
            let stdout: String
            if values.flags.contains("json") {
                let data = try AgentBarJSON.encodeRedacted(payload, pretty: values.flags.contains("pretty"))
                guard let json = String(bytes: data, encoding: .utf8) else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                stdout = json
            } else {
                let remaining = evaluation.remainingPercent
                    .map { "\(self.guardPercentString($0)) remaining" } ?? "unknown"
                stdout = "\(provider.rawValue) \(key.rawValue) binding: \(remaining) — "
                    + "\(evaluation.decision.rawValue.uppercased()) "
                    + "(minimum \(self.guardPercentString(minimum)); account policy enforced)"
            }
            return GuardCommandOutput(stdout: stdout, stderr: "", exitCode: evaluation.exitCode)
        } catch let error as CLIArgumentError {
            return GuardCommandOutput(stdout: "", stderr: error.localizedDescription, exitCode: 64)
        } catch {
            return GuardCommandOutput(stdout: "", stderr: "Account quota is unavailable.", exitCode: 69)
        }
    }
}

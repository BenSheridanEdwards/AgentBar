import AgentBarKit
import CodexBarCore
import Foundation

/// The external tool owns its credential transaction; AgentBarService owns locks, leases and post-checks.
public struct ClaudeSwapSwitcher: AccountSwitcher {
    private let config: ProviderConfig
    private let homes: AgentBarHomes

    public init(config: ProviderConfig, homes: AgentBarHomes) {
        self.config = config
        self.homes = homes
    }

    public var isAvailable: Bool {
        self.config.claudeSwapEnabled == true && self.config.resolvedClaudeSwapSource == .claudeSwap &&
            self.config.sanitizedClaudeSwapExecutablePath != nil
    }

    public func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        guard plan.provider == .claude, plan.targetRef.provider == .claude else {
            throw SwitchRefusal(
                code: .switcherUnavailable,
                detail: "No Agent Bar adapter is available for this account")
        }
        // Changing providers transfers the task without changing Claude's machine-wide credentials.
        if plan.handoffRequired { return SwitchOutcome() }
        guard plan.scope == .machine else {
            throw SwitchRefusal(code: .scopeUnsupported, detail: "Claude does not support scope agent")
        }
        guard self.isAvailable, let executablePath = self.config.sanitizedClaudeSwapExecutablePath else {
            throw SwitchRefusal(
                code: .switcherUnavailable,
                detail: "Agent Bar requires a configured claude-swap adapter")
        }
        guard plan.targetRef.source == .claudeSwap,
              let slot = Int(plan.targetRef.opaqueID), slot > 0
        else {
            throw SwitchRefusal(code: .unknownTarget, detail: "The target Claude account has no valid slot")
        }
        var environment = self.homes.baseEnvironment
        guard environment["SSH_CONNECTION"] == nil, environment["SSH_TTY"] == nil else {
            throw SwitchRefusal(code: .guiSessionRequired, detail: "Agent Bar requires a GUI session to switch Claude")
        }
        environment["HOME"] = self.homes.userHome.path
        do {
            _ = try await ClaudeSwapAccountReader.switchAccount(
                executablePath: executablePath, accountNumber: slot, environment: environment)
        } catch {
            throw SwitchRefusal(code: .adapterFailed, detail: "claude-swap reported an error")
        }
        // A failed verification must not roll back a claim after the credential transaction has completed.
        let list = try? await ClaudeSwapAccountReader.readAccountList(
            executablePath: executablePath, environment: environment)
        return SwitchOutcome(warnings: list?.activeAccountNumber == slot ? [] : ["switch-not-observed"])
    }
}

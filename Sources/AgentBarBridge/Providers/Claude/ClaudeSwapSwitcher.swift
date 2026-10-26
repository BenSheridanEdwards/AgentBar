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
        if plan.handoffRequired { return try await self.handoff(plan) }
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
        let transaction: ClaudeSwapAccountSwitchResult
        do {
            transaction = try await ClaudeSwapAccountReader.switchAccount(
                executablePath: executablePath, accountNumber: slot, environment: environment)
        } catch {
            throw SwitchRefusal(code: .adapterFailed, detail: "claude-swap reported an error")
        }
        // A failed verification must not roll back a claim after the credential transaction has completed.
        do {
            let list = try await ClaudeSwapAccountReader.readAccountList(
                executablePath: executablePath, environment: environment)
            return SwitchOutcome(warnings: list.activeAccountNumber == slot ? [] : ["switch-not-observed"])
        } catch ClaudeOAuthFetchError.rateLimited {
            // The validated transaction names its resulting slot. A deliberately deferred usage read
            // supplies no contradictory evidence and must not turn that result into a failed observation.
            let observed = transaction.switched || transaction.fromAccountNumber == slot
            return SwitchOutcome(warnings: observed ? [] : ["switch-not-observed"])
        } catch {
            return SwitchOutcome(warnings: ["switch-not-observed"])
        }
    }

    private func handoff(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        let refusal = SwitchRefusal(
            code: .handoffTargetNotLive,
            detail: "Agent Bar requires the handoff target to be the live Claude account")
        guard self.isAvailable, let executablePath = self.config.sanitizedClaudeSwapExecutablePath,
              plan.targetRef.source == .claudeSwap,
              let slot = Int(plan.targetRef.opaqueID), slot > 0,
              self.homes.baseEnvironment["SSH_CONNECTION"] == nil,
              self.homes.baseEnvironment["SSH_TTY"] == nil
        else { throw refusal }
        var environment = self.homes.baseEnvironment
        environment["HOME"] = self.homes.userHome.path
        // AgentBarService holds the switch lock here. A handoff cannot change Claude's live credentials.
        let list = try? await ClaudeSwapAccountReader.readAccountList(
            executablePath: executablePath, environment: environment)
        guard list?.activeAccountNumber == slot else { throw refusal }
        return SwitchOutcome()
    }
}

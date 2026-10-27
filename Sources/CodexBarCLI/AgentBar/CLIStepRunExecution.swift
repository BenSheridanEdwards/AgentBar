import AgentBarBridge
import AgentBarKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension CodexBarCLI {
    static func stepRun(
        request: StepRunRequest,
        runtime: AgentBarCLIRuntime,
        environment: [String: String],
        cwd: URL,
        tuning: StepRunTuning = .init(),
        usage: (@Sendable () async -> StepUsageReading?)? = nil) async -> StepRunOutput
    {
        let child = StepChildProcess()
        let monitor = CLITerminationSignalMonitor { child.forward($0) }
        defer { monitor.cancel() }
        var record = StepRunRecord(
            id: UUID().uuidString,
            agent: request.agent,
            role: request.role,
            task: request.task,
            start: tuning.now())
        record.overrideReason = request.overrideFloor ? request.reason : nil
        var output = StepRunOutput(exitCode: 78)
        var registered = false
        var lastReading: StepUsageReading?
        var decision = StepWatchDecision(
            reason: nil,
            burnRate: 0,
            overridden: false)
        do {
            guard !tuning.stdinIsTerminal() else { throw StepLaunchFailure.interactiveInput }
            let selection = try await runtime.service.beginStep(
                agent: AgentID(rawValue: request.agent)!,
                role: request.role,
                task: request.task,
                provider: request.provider,
                marginPercent: request.marginPercent)
            if let account = selection.account {
                registered = true
                record.account = account.accountKey.rawValue
                record.provider = account.provider
                record.remainingStart = selection.remaining
                let floor = max(15, runtime.config.accountPolicy.floorPercent(for: account.provider) ?? 15)
                guard let remaining = selection.remaining, remaining > floor + request.marginPercent else {
                    throw StepLaunchFailure.insufficientHeadroom(selection.diagnostic)
                }
                var childEnvironment = try await self.stepEnvironment(
                    account: account,
                    request: request,
                    runtime: runtime,
                    inherited: environment)
                let started = record.start
                let source: @Sendable () async -> StepUsageReading? = usage ?? {
                    await self.stepUsage(
                        account: account,
                        runtime: runtime,
                        cwd: cwd,
                        since: started,
                        pollSeconds: request.pollSeconds)
                }
                if let signal = child.forwardedSignal { throw StepLaunchFailure.interrupted(signal) }
                if Task.isCancelled { throw StepLaunchFailure.interrupted(SIGINT) }
                childEnvironment["AGENTBAR_RUN_ID"] = record.id
                try child.start(
                    command: request.command,
                    environment: childEnvironment,
                    cwd: cwd)
                do {
                    try await FileStepRunStore(paths: runtime.switchAdapters.paths).saveActive(ActiveStepRun(
                        id: record.id,
                        pid: child.processID,
                        accountKey: account.accountKey,
                        provider: account.provider))
                } catch {
                    // The watcher still owns child cleanup if publication failed.
                    child.forward(SIGTERM)
                }
                var watchRequest = request
                watchRequest.provider = account.provider
                let overrideRecord = record
                let watched = await self.watchStep(
                    child: child,
                    request: watchRequest,
                    runtime: runtime,
                    tuning: tuning,
                    source: StepWatchSource(read: source, onOverride: { decision, reading in
                        await self.auditStep(
                            .floorOverride,
                            record: overrideRecord,
                            runtime: runtime,
                            remaining: reading?.remaining,
                            reason: decision.reason)
                    }))
                try? await FileStepRunStore(paths: runtime.switchAdapters.paths).removeActive(id: record.id)
                decision = watched.decision
                lastReading = watched.reading
                record.remainingStart = watched.initialRemaining ?? record.remainingStart
                record.remainingEnd = lastReading?.remaining
                output.exitCode = watched.exitCode
                record.handoff = decision.shouldStop
                record.reason = record.handoff ? decision.reason : watched.terminationReason
                record.suppressedReason = watched.suppressedReason
                if watched.terminationReason == "claim-lost" { output.stderr = "Run claim lost" }
            } else {
                output.exitCode = 77
                output.stderr = "No eligible account.\n" + selection.diagnostic
            }
        } catch let failure as StepLaunchFailure {
            switch failure {
            case .interactiveInput:
                output.stderr = "Run refused: non-interactive launcher steps only; "
                    + "redirect stdin from a file or /dev/null."
            case let .insufficientHeadroom(diagnostic):
                output.exitCode = 77
                output.stderr = "No eligible account with headroom above floor + margin.\n" + diagnostic
            case let .interrupted(signal):
                output.exitCode = 128 + signal
                output.stderr = "Run interrupted before launch."
            case .commandUnavailable:
                output.exitCode = 127
                output.stderr = "Run command not found / not executable."
            }
        } catch let refusal as SwitchRefusal {
            output.exitCode = [.lockBusy, .leaseCap, .leaseConflict].contains(refusal.code) ? 75 : 78
            output.stderr = refusal.detail
        } catch {
            output.stderr = "Run refused: the account environment or state is unavailable."
        }
        record.exitCode = output.exitCode
        record.end = tuning.now()
        record.durationSeconds = max(0, record.end.timeIntervalSince(record.start))
        if let start = record.remainingStart, let end = record.remainingEnd { record.usageDelta = start - end }
        // A cancelled task cannot acquire FileSwitchLock. Complete release and persistence in a drained task.
        return await self.finishStep(
            completion: StepRunCompletion(
                record: record,
                output: output,
                reading: lastReading,
                decision: decision,
                registered: registered),
            runtime: runtime,
            cwd: cwd)
    }

    private static func stepEnvironment(
        account: AccountMapping,
        request: StepRunRequest,
        runtime: AgentBarCLIRuntime,
        inherited: [String: String]) async throws -> [String: String]
    {
        var environment = inherited
        switch account.provider {
        case .codex:
            guard let resolved = try await runtime.switchAdapters.environment(
                for: account,
                scope: .agent),
                let home = resolved.codexHome else { throw SwitchEnvironmentResolutionError.unavailable }
            environment["CODEX_HOME"] = home
            for key in resolved.unset {
                environment.removeValue(forKey: key)
            }
        case .claude:
            // beginStep verified the live slot. Never inherit a process override that could select another account.
            environment["HOME"] = runtime.switchAdapters.homes.userHome.path
            environment.removeValue(forKey: "CLAUDE_CONFIG_DIR")
            for key in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN"] {
                environment.removeValue(forKey: key)
            }
            let directory = runtime.switchAdapters.homes.userHome.appendingPathComponent(".claude").path
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(
                atPath: directory,
                isDirectory: &isDirectory), isDirectory.boolValue
            else { throw SwitchEnvironmentResolutionError.unavailable }
        case .grok, .opencodego: throw SwitchEnvironmentResolutionError.unavailable
        }
        environment["AGENTBAR_STEP_ACCOUNT"] = account.accountKey.rawValue
        environment["AGENTBAR_STEP_AGENT"] = request.agent
        environment["AGENTBAR_STEP_PROVIDER"] = account.provider.rawValue
        return environment
    }

    private static func stepUsage(
        account: AccountMapping,
        runtime: AgentBarCLIRuntime,
        cwd: URL,
        since: Date,
        pollSeconds: Double) async -> StepUsageReading?
    {
        if account.provider == .codex,
           let env = try? await runtime.switchAdapters.environment(
               for: account,
               scope: .agent),
           let home = env.codexHome,
           let rollout = CodexStepRolloutReader(
               home: URL(fileURLWithPath: home),
               cwd: cwd.path).latest(since: since),
           let measured = rollout.measuredAt,
           runtime.clock.now().timeIntervalSince(measured) <= max(60, 2 * pollSeconds)
        { return rollout }
        guard let fallback = try? await runtime.service.usage(provider: account.provider).accounts.first(where: {
            $0.accountKey == account.accountKey
        }), fallback.usageFresh, let remaining = fallback.remainingPercentBinding else { return nil }
        var reading = StepUsageReading(remaining: remaining)
        reading.measuredAt = fallback.measuredAt
        reading.window = fallback.bindingWindow
        reading.resetsAt = fallback.bindingWindow.flatMap { fallback.windows[$0]?.resetsAt }
        return reading
    }

    private static func auditStep(
        _ action: SwitchAuditRecord.Action,
        record: StepRunRecord,
        runtime: AgentBarCLIRuntime,
        remaining: Double?,
        reason: String? = nil) async
    {
        guard let provider = record.provider else { return }
        await runtime.audit.append(SwitchAuditRecord(
            ts: runtime.clock.now(),
            machine: runtime.config.machine.id,
            actor: .init(
                kind: .agent,
                agentId: AgentID(rawValue: record.agent),
                role: record.role),
            surface: .cli,
            action: action,
            scope: .agent,
            scopeSource: .request,
            applied: true,
            provider: provider,
            from: record.account.flatMap(AccountKey.init(rawValue:)),
            policy: .init(
                fromBinding: remaining,
                floor: max(15, runtime.config.accountPolicy.floorPercent(for: provider) ?? 15),
                override: record.overrideReason != nil),
            result: .ok,
            warnings: (reason.map { [$0] } ?? []) + (record.warnings ?? [])))
    }

    private static func finishStep(
        completion: StepRunCompletion,
        runtime: AgentBarCLIRuntime,
        cwd: URL) async -> StepRunOutput
    {
        await Task.detached {
            var record = completion.record
            let reading = completion.reading
            let decision = completion.decision
            var output = completion.output
            if let reading, let account = record.account.flatMap(AccountKey.init(rawValue:)) {
                let persisted = await runtime.service.recordStepFloor(
                    account: account,
                    reading: reading,
                    handoffReason: record.handoff ? record.reason : nil)
                if !persisted {
                    output.stderr += "\nWarning: account cooldown could not be saved; do not relaunch on this account."
                    record.warnings = (record.warnings ?? []) + ["floor-cooldown-not-persisted"]
                }
            }
            if completion.registered {
                do { _ = try await runtime.service.unregister(.init(agentId: record.agent)) } catch {
                    output.stderr += "\nAgent cleanup failed; the lease will expire."
                }
            }
            if record.handoff {
                await self.auditStep(
                    .floorHandoff,
                    record: record,
                    runtime: runtime,
                    remaining: record.remainingEnd,
                    reason: record.reason)
            }
            if record.reason == "claim-lost" {
                await self.auditStep(
                    .runStopped,
                    record: record,
                    runtime: runtime,
                    remaining: record.remainingEnd,
                    reason: record.reason)
            }
            let handoff = record.handoff ? StepHandoff(
                run: record,
                remaining: record.remainingEnd,
                burnRate: decision.burnRate,
                sessionID: reading?.sessionID,
                cwd: cwd.path) : nil
            do {
                output.handoffPath = try await FileStepRunStore(paths: runtime.switchAdapters.paths).finish(
                    record,
                    handoff: handoff)?.path
            } catch { output.stderr += "\nRun history could not be saved." }
            return output
        }.value
    }
}

private struct StepRunCompletion: Sendable {
    let record: StepRunRecord
    let output: StepRunOutput
    let reading: StepUsageReading?
    let decision: StepWatchDecision
    let registered: Bool
}

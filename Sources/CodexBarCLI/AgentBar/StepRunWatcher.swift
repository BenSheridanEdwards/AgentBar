import AgentBarKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

struct StepWatchSource: Sendable {
    let read: @Sendable () async -> StepUsageReading?
    let onOverride: @Sendable (StepWatchDecision, StepUsageReading?) async -> Void
}

struct StepWatchedRun: Sendable {
    let exitCode: Int32
    let reading: StepUsageReading?
    let initialRemaining: Double?
    let decision: StepWatchDecision
    let suppressedReason: String?
    let terminationReason: String?
}

extension CodexBarCLI {
    static func watchStep(
        child: any StepRunningChild,
        request: StepRunRequest,
        runtime: AgentBarCLIRuntime,
        tuning: StepRunTuning,
        source: StepWatchSource) async -> StepWatchedRun
    {
        let heartbeat = Task {
            var next = tuning.now()
            while !Task.isCancelled {
                if tuning.now() >= next {
                    do {
                        let id = AgentID(rawValue: request.agent)!
                        _ = try await runtime.registry.heartbeat(AgentHeartbeat(agentID: id))
                        let now = runtime.clock.now()
                        let machine = runtime.config.machine.id
                        let ttl = Double(runtime.config.accountPolicy.leases.ttlSeconds)
                        try await runtime.leases.mutate { leases throws(SwitchRefusal) in
                            let local = leases.filter { $0.machine == machine }
                            guard local.contains(where: { $0.agentId == id && $0.expiresAt > now }) else {
                                throw SwitchRefusal(
                                    code: .leaseConflict,
                                    detail: "Run claim expired")
                            }
                            return (
                                leases.filter { $0.machine != machine }
                                    + LeaseLedger.renew(
                                        agent: id,
                                        in: local,
                                        ttl: ttl,
                                        now: now),
                                ())
                        }
                    } catch {
                        if !Task.isCancelled { child.forward(SIGTERM, reason: "claim-lost") }
                        return
                    }
                    next = tuning.now().addingTimeInterval(min(
                        tuning.heartbeatSeconds, Double(runtime.config.accountPolicy.leases.ttlSeconds) / 3))
                }
                await tuning.sleep(min(0.25, tuning.heartbeatSeconds / 2))
            }
        }
        var watcher = StepWatcher(
            pollSeconds: request.pollSeconds,
            marginPercent: request.marginPercent,
            overrideFloor: request.overrideFloor,
            floorPercent: runtime.config.accountPolicy.floorPercent(for: request.provider ?? .codex) ?? 15)
        var reading = await source.read()
        let initialRemaining = reading?.remaining
        var sessionID = reading?.sessionID
        var decision = watcher.observe(reading, at: tuning.now())
        var suppressedReason: String?
        var nextPoll = tuning.now().addingTimeInterval(request.pollSeconds)
        var stoppingAt: Date?
        var sentTerminate = false
        var sentKill = false
        var childExit: Int32?
        while true {
            let now = tuning.now()
            if decision.overridden, suppressedReason == nil {
                suppressedReason = decision.reason
                await source.onOverride(decision, reading)
            }
            if Task.isCancelled, child.forwardedSignal == nil { child.forward(SIGINT) }
            if stoppingAt == nil, decision.shouldStop || child.forwardedSignal != nil {
                stoppingAt = now
                if decision.shouldStop { child.send(SIGINT) }
            }
            childExit = child.pollExit()
            if childExit != nil, !child.groupExists { break }
            // A completed launcher cannot leave descendants spending after its lease is released.
            if childExit != nil, stoppingAt == nil {
                stoppingAt = now.addingTimeInterval(-tuning.interruptGrace)
            }
            if let stoppingAt {
                let elapsed = now.timeIntervalSince(stoppingAt)
                if elapsed >= tuning.interruptGrace, !sentTerminate {
                    child.send(SIGTERM)
                    sentTerminate = true
                }
                if elapsed >= tuning.interruptGrace + tuning.terminateGrace, !sentKill {
                    child.send(SIGKILL)
                    sentKill = true
                }
                // Grandchild zombies can outlive the group leader until the OS reaps them.
                if sentKill, childExit != nil { break }
            } else if now >= nextPoll {
                reading = await source.read()
                sessionID = reading?.sessionID ?? sessionID
                decision = watcher.observe(
                    reading,
                    at: tuning.now())
                nextPoll = tuning.now().addingTimeInterval(request.pollSeconds)
                continue
            }
            await tuning.sleep(min(0.25, request.pollSeconds / 4))
        }
        heartbeat.cancel()
        await heartbeat.value
        if !decision.shouldStop { reading = await source.read() }
        if reading == nil, let sessionID {
            reading = StepUsageReading(remaining: nil)
            reading?.sessionID = sessionID
        }
        let exitCode = decision.shouldStop ? 76 : (child.forwardedSignal.map { 128 + $0 } ?? childExit ?? 78)
        return StepWatchedRun(
            exitCode: exitCode,
            reading: reading,
            initialRemaining: initialRemaining,
            decision: decision,
            suppressedReason: suppressedReason,
            terminationReason: child.terminationReason)
    }
}

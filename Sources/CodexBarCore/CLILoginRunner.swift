#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// Owns the lifecycle of CLI logins that wait for browser approval and retain diagnostic output on failure.
package enum CLILoginRunner {
    package struct Result: Equatable, Sendable {
        package enum Outcome: Equatable, Sendable {
            case success
            case cancelled
            case timedOut
            case failed(status: Int32)
            case missingBinary
            case launchFailed(String)
        }

        package let outcome: Outcome
        package let output: String

        package init(outcome: Outcome, output: String) {
            self.outcome = outcome
            self.output = output
        }
    }

    package struct Request: Sendable {
        package let executable: String?
        @ProcessEnvironment package private(set) var environment: [String: String]
        package let workingDirectory: URL
        package let timeout: TimeInterval
        package let outputDrainTimeout: TimeInterval

        package init(
            executable: String?,
            environment: [String: String],
            workingDirectory: URL,
            timeout: TimeInterval,
            outputDrainTimeout: TimeInterval)
        {
            self.executable = executable
            self.environment = environment
            self.workingDirectory = workingDirectory
            self.timeout = timeout
            self.outputDrainTimeout = outputDrainTimeout
        }
    }

    package static func run(
        _ request: Request,
        processRunner: any CLILoginProcessRunning,
        onProgress: (@Sendable (String) -> Void)? = nil) async -> Result
    {
        await processRunner.run(request, onProgress: onProgress)
    }
}

/// Foundation process ownership is confined to this adapter; callers can supply an entirely fake runner.
package struct FoundationCLILoginProcessRunner: CLILoginProcessRunning {
    private typealias Result = CLILoginRunner.Result
    private let sleep: @Sendable (Duration) async throws -> Void

    package init(sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.sleep = sleep
    }

    package func run(
        _ request: CLILoginRunner.Request,
        onProgress: (@Sendable (String) -> Void)?) async -> CLILoginRunner.Result
    {
        await BoundedTaskJoinTiming.$sleep.withValue(self.sleep) {
            await self.execute(request, onProgress: onProgress)
        }
    }

    private func execute(
        _ request: CLILoginRunner.Request,
        onProgress: (@Sendable (String) -> Void)?) async -> Result
    {
        guard !Task.isCancelled else { return Result(outcome: .cancelled, output: "") }
        guard let executable = request.executable else { return Result(outcome: .missingBinary, output: "") }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [executable, "login"]
        process.environment = request.environment
        process.currentDirectoryURL = request.workingDirectory

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let stdoutCapture = ProcessPipeCapture(pipe: stdout)
        let stderrCapture = ProcessPipeCapture(pipe: stderr)
        defer {
            stdoutCapture.stop()
            stderrCapture.stop()
            try? stdout.fileHandleForWriting.close()
            try? stderr.fileHandleForWriting.close()
        }

        let termination = ProcessTermination()
        process.terminationHandler = { process in
            termination.resolve(process.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            return Result(outcome: .launchFailed(error.localizedDescription), output: "")
        }
        let pid = process.processIdentifier
        let processGroup: pid_t? = setpgid(pid, pid) == 0 ? pid : nil
        stdoutCapture.start()
        stderrCapture.start()

        let progressTask = onProgress.map { onProgress in
            Task {
                await self.pollProgress(stdout: stdoutCapture, stderr: stderrCapture, onProgress: onProgress)
            }
        }
        let exitTask = Task<Int32, Error> { await termination.wait() }
        let join = BoundedTaskJoin(sourceTask: exitTask)
        let outcome: Result.Outcome
        switch await join.value(joinGrace: Self.duration(request.timeout)) {
        case let .value(status):
            outcome = status == 0 ? .success : .failed(status: status)
        case .failure:
            outcome = .cancelled
            SubprocessRunner.terminateProcess(process, processGroup: processGroup)
        case .timedOut:
            outcome = .timedOut
            SubprocessRunner.terminateProcess(process, processGroup: processGroup)
        }
        progressTask?.cancel()
        await progressTask?.value

        async let outData = stdoutCapture.finish(timeout: Self.duration(request.outputDrainTimeout))
        async let errData = stderrCapture.finish(timeout: Self.duration(request.outputDrainTimeout))
        let output = await Self.combinedOutput(stdout: outData, stderr: errData)
        return Result(outcome: outcome, output: String(output.prefix(4000)))
    }

    private static func duration(_ timeout: TimeInterval) -> Duration {
        // Bound before converting floating-point seconds; infinity and rounded integer limits must not trap.
        let maximumSeconds = Double(Int64.max / 1_000_000_000)
        return .seconds(timeout.isFinite ? max(0, min(timeout, maximumSeconds)) : maximumSeconds)
    }

    private static func combinedOutput(stdout: Data, stderr: Data) -> String {
        let out = ProcessPipeCapture.decodeUTF8(stdout)
        let err = ProcessPipeCapture.decodeUTF8(stderr)
        let merged = out.isEmpty || err.isEmpty ? out + err : out + "\n" + err
        return merged.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func pollProgress(
        stdout: ProcessPipeCapture,
        stderr: ProcessPipeCapture,
        onProgress: @escaping @Sendable (String) -> Void) async
    {
        while !Task.isCancelled {
            let output = Self.combinedOutput(stdout: stdout.currentSnapshot(), stderr: stderr.currentSnapshot())
            if output.contains("http://") || output.contains("https://") {
                guard !Task.isCancelled else { return }
                onProgress(output)
                return
            }
            do {
                try await self.sleep(.milliseconds(500))
            } catch {
                return
            }
        }
    }
}

package protocol CLILoginProcessRunning: Sendable {
    func run(
        _ request: CLILoginRunner.Request,
        onProgress: (@Sendable (String) -> Void)?) async -> CLILoginRunner.Result
}

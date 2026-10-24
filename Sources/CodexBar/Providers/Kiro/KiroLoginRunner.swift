import CodexBarCore
import Foundation

enum KiroLoginRunner {
    static func run(
        timeout: TimeInterval = 120,
        outputDrainTimeout: TimeInterval = 3,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        loginPATH: [String]? = LoginShellPathCache.shared.current,
        onProgress: (@Sendable (String) -> Void)? = nil) async -> CLILoginRunner.Result
    {
        var env = environment
        env["PATH"] = PathBuilder.effectivePATH(
            purposes: [.rpc, .tty, .nodeTooling],
            env: env,
            loginPATH: loginPATH)

        return await CLILoginRunner.run(
            .init(
                executable: BinaryLocator.resolveKiroCLIBinary(env: env, loginPATH: loginPATH),
                environment: env,
                workingDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                timeout: timeout,
                outputDrainTimeout: outputDrainTimeout),
            processRunner: FoundationCLILoginProcessRunner(sleep: BoundedTaskJoinTiming.sleep),
            onProgress: onProgress)
    }
}

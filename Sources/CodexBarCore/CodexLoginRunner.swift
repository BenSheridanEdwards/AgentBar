import Foundation

package enum CodexLoginRunner {
    package struct Context: Sendable {
        @ProcessEnvironment package private(set) var environment: [String: String]
        package let loginPATH: [String]?
        package let workingDirectory: URL
        package let resolveExecutable: @Sendable ([String: String], [String]?) -> String?
        package let processRunner: any CLILoginProcessRunning

        package init(
            environment: [String: String],
            loginPATH: [String]?,
            workingDirectory: URL,
            resolveExecutable: @escaping @Sendable ([String: String], [String]?) -> String?,
            processRunner: any CLILoginProcessRunning)
        {
            self.environment = environment
            self.loginPATH = loginPATH
            self.workingDirectory = workingDirectory
            self.resolveExecutable = resolveExecutable
            self.processRunner = processRunner
        }
    }

    package static func run(
        homePath: String?,
        timeout: TimeInterval = 120,
        outputDrainTimeout: TimeInterval = 3,
        context: Context,
        onProgress: (@Sendable (String) -> Void)? = nil) async -> CLILoginRunner.Result
    {
        var env = context.environment
        env["PATH"] = PathBuilder.effectivePATH(
            purposes: [.rpc, .tty, .nodeTooling],
            env: env,
            loginPATH: context.loginPATH,
            home: "")
        env = CodexHomeScope.scopedEnvironment(base: env, codexHome: homePath)

        return await CLILoginRunner.run(
            .init(
                executable: context.resolveExecutable(env, context.loginPATH),
                environment: env,
                workingDirectory: context.workingDirectory,
                timeout: timeout,
                outputDrainTimeout: outputDrainTimeout),
            processRunner: context.processRunner,
            onProgress: onProgress)
    }
}

package struct DefaultManagedCodexLoginRunner: ManagedCodexLoginRunning {
    private let context: CodexLoginRunner.Context

    package init(context: CodexLoginRunner.Context) {
        self.context = context
    }

    package func run(homePath: String, timeout: TimeInterval) async -> CLILoginRunner.Result {
        await CodexLoginRunner.run(homePath: homePath, timeout: timeout, context: self.context)
    }
}

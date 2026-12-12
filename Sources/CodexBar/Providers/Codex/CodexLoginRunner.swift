import CodexBarCore
import Foundation

extension CodexLoginRunner {
    static func run(timeout: TimeInterval = 120) async -> CLILoginRunner.Result {
        await self.run(
            homePath: nil,
            timeout: timeout,
            context: .init(
                environment: ProcessInfo.processInfo.environment,
                loginPATH: LoginShellPathCache.shared.current,
                workingDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                resolveExecutable: { env, paths in BinaryLocator.resolveCodexBinary(env: env, loginPATH: paths) },
                processRunner: FoundationCLILoginProcessRunner(sleep: { try await Task.sleep(for: $0) })))
    }
}

import CodexBarCore
import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum FloorProcessScanner {
    public static func scan() -> [FloorProcess] {
        guard !TestProcessSafety.isRunning else { return [] }
        #if canImport(Darwin)
        return DarwinProcessEnumerator.allPIDs().compactMap { pid in
            guard let environment = DarwinProcessEnumerator.environment(
                pid: pid,
                names: ["CODEX_HOME", "HOME", "AGENTBAR_RUN_ID"]) else { return nil }
            let isCodex: Bool = if environment["CODEX_HOME"]?.isEmpty != false,
                                   let executable = DarwinProcessEnumerator.executablePath(pid: pid)
            {
                URL(fileURLWithPath: executable).lastPathComponent.lowercased() == "codex"
            } else {
                false
            }
            return FloorProcess(pid: pid, selectors: environment, isCodex: isCodex)
        }
        #else
        return []
        #endif
    }

    /// Call only after matching a private active run record and its unique environment marker.
    public static func terminate(_ pid: Int32) {
        guard !TestProcessSafety.isRunning, pid > 1 else { return }
        #if canImport(Darwin)
        _ = kill(pid, SIGTERM)
        #endif
    }
}

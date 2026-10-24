import AgentBarKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Checks local process existence without sending a signal.
public struct ProcessPIDLiveness: PIDLiveness {
    public init() {}

    public func isRunning(_ pid: Int32) -> Bool? {
        guard AgentRegistryLimits.pidRange.contains(pid) else { return nil }
        if kill(pid, 0) == 0 { return true }
        switch errno {
        case ESRCH: return false
        case EPERM: return true
        default: return nil
        }
    }
}

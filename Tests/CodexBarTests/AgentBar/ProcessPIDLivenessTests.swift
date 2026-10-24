import AgentBarBridge
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

struct ProcessPIDLivenessTests {
    @Test
    func `the current process is running`() {
        #expect(ProcessPIDLiveness().isRunning(getpid()) == true)
    }

    @Test
    func `an absent process is not running`() {
        #expect(ProcessPIDLiveness().isRunning(Int32.max) == false)
    }
}

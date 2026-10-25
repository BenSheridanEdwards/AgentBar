import Foundation
import Testing
@testable import CodexBarCLI

struct CLIServeExecutorTests {
    @Test
    func `listening leaves the cooperative executor available to stop the server`() async throws {
        let server = CLILocalHTTPServer(host: "127.0.0.1", port: 0) { _ in
            CLILocalHTTPResponse(status: .ok, body: Data())
        }
        let (starts, started) = AsyncStream<Void>.makeStream()
        let watchdogFired = DispatchSemaphore(value: 0)
        let watchdog = DispatchWorkItem {
            watchdogFired.signal()
            started.finish()
            server.stop()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: watchdog)
        defer {
            watchdog.cancel()
            started.finish()
            server.stop()
        }
        let serving = Task { try await server.run { started.yield() } }
        var iterator = starts.makeAsyncIterator()
        _ = await iterator.next()
        // With LIBDISPATCH_COOPERATIVE_POOL_STRICT=1, the old accept loop prevents this
        // continuation from running until the independent watchdog stops the server.
        let watchdogWasRequired = Self.didFire(watchdogFired)
        #expect(!watchdogWasRequired)
        server.stop()
        try await serving.value
    }

    private static func didFire(_ semaphore: DispatchSemaphore) -> Bool {
        semaphore.wait(timeout: .now()) == .success
    }

    @Test
    func `socket accept loop runs outside the cooperative executor`() async throws {
        let server = CLILocalHTTPServer(host: "127.0.0.1", port: 0) { _ in
            CLILocalHTTPResponse(status: .ok, body: Data())
        }
        defer { server.stop() }
        try await server.run {
            // This callback runs immediately before the blocking poll/accept loop. A Swift task
            // here means one cooperative worker stays occupied until another task stops the server.
            let isSwiftTask = withUnsafeCurrentTask { $0 != nil }
            #expect(!isSwiftTask)
            #expect(server.listeningPort != nil)
            server.stop()
        }
    }
}

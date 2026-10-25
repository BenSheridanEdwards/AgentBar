import Foundation
import Testing
@testable import CodexBarCLI

@Suite(.serialized)
struct CLIServeExecutorTests {
    @Test
    func `listening server can be stopped by a cooperative task`() async throws {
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
        // Strict cooperative pool mode makes this a starvation check; on wider pools it
        // covers stop/lifecycle behavior. The accept-loop test checks executor placement directly.
        let watchdogWasRequired = Self.didFire(watchdogFired)
        #expect(!watchdogWasRequired)
        server.stop()
        try await serving.value
    }

    @Test
    func `blocked socket queues do not hold up other connections or listeners`() async {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                let blocked = CLILocalHTTPSocketIO.makeQueue(label: "test.http.blocked")
                let connection = CLILocalHTTPSocketIO.makeQueue(label: "test.http.connection")
                let listener = CLILocalHTTPSocketIO.makeQueue(label: "test.http.accept")
                let entered = DispatchSemaphore(value: 0)
                let release = DispatchSemaphore(value: 0)
                let finished = DispatchSemaphore(value: 0)
                // A barrier parks the queue deterministically, independent of the host CPU count.
                // Sharing a concurrent queue makes both unrelated operations wait behind it.
                blocked.async(flags: .barrier) {
                    entered.signal()
                    release.wait()
                    finished.signal()
                }
                #expect(entered.wait(timeout: .now() + 5) == .success)
                let connectionRan = DispatchSemaphore(value: 0)
                let listenerRan = DispatchSemaphore(value: 0)
                connection.async { connectionRan.signal() }
                listener.async { listenerRan.signal() }
                #expect(connectionRan.wait(timeout: .now() + 1) == .success)
                #expect(listenerRan.wait(timeout: .now() + 1) == .success)
                release.signal()
                #expect(finished.wait(timeout: .now() + 5) == .success)
                continuation.resume()
            }
        }
    }

    @Test
    func `socket queue serializes blocking operations`() async {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                let queue = CLILocalHTTPSocketIO.makeQueue(label: "test.http.order")
                let entered = DispatchSemaphore(value: 0)
                let release = DispatchSemaphore(value: 0)
                let secondRan = DispatchSemaphore(value: 0)
                queue.async {
                    entered.signal()
                    release.wait()
                }
                #expect(entered.wait(timeout: .now() + 5) == .success)
                queue.async { secondRan.signal() }
                #expect(secondRan.wait(timeout: .now() + 0.1) == .timedOut)
                release.signal()
                // Join all queued work before the fixture leaves scope.
                queue.sync(flags: .barrier) {}
                continuation.resume()
            }
        }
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

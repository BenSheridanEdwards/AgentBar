import Foundation
import Testing
@testable import CodexBarCore

struct SubprocessRunnerExecutorTests {
    @Test
    func `cancelling a subprocess does not occupy the caller during termination grace`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let ready = root.appendingPathComponent("ready")
        let input = Pipe()
        defer { try? input.fileHandleForWriting.close() }
        let task = Task {
            try await SubprocessRunner.run(
                binary: "/bin/sh",
                arguments: ["-c", "trap '' TERM; printf ready > \"$1\"; read value", "fixture", ready.path],
                environment: [:],
                timeout: 30,
                standardInput: input,
                label: "cancellation-executor-fixture")
        }
        defer { task.cancel() }
        let readyDeadline = ContinuousClock.now + .seconds(10)
        while !FileManager.default.fileExists(atPath: ready.path), ContinuousClock.now < readyDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: ready.path))

        // A SIGTERM-ignoring child forces the existing 400 ms grace period. Cancellation must enqueue
        // that blocking work, rather than making the caller occupy a cooperative worker for the grace.
        let start = ContinuousClock.now
        task.cancel()
        #expect(ContinuousClock.now - start < .milliseconds(200))
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

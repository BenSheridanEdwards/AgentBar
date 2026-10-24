import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

enum CLIMCPStdio {
    static func writeDiagnostic(_ text: String, to handle: FileHandle) {
        // Clients may close both output streams together. Diagnostics must never prevent exit.
        try? handle.write(contentsOf: Data(text.utf8))
    }

    static func input(handle: FileHandle) -> AsyncStream<Data> {
        let queue = DispatchQueue(label: "agentbar.mcp.stdin", qos: .utility)
        // Demand-driven reads keep at most one 64 KiB chunk in flight while a tool is running.
        // An eager thread feeding an unbounded AsyncStream could bypass the protocol's line cap.
        return AsyncStream(unfolding: {
            await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: self.readChunk(from: handle))
                }
            }
        })
    }

    static func writer(handle: FileHandle) -> @Sendable (Data) async throws -> Void {
        let output = Output(handle: handle)
        return { try await output.write($0) }
    }

    private static func readChunk(from handle: FileHandle) -> Data? {
        // FileHandle.read(upToCount:) can wait to fill the chunk on a pipe. POSIX read returns
        // as soon as bytes arrive, so a small request is answered while the client keeps stdin open.
        var data = Data(count: 65536)
        let count = data.withUnsafeMutableBytes { bytes in
            var count: Int
            repeat {
                count = read(handle.fileDescriptor, bytes.baseAddress, bytes.count)
            } while count < 0 && errno == EINTR
            return count
        }
        guard count > 0 else { return nil }
        data.count = count
        return data
    }

    private actor Output {
        let handle: FileHandle

        init(handle: FileHandle) { self.handle = handle }

        func write(_ data: Data) throws {
            // MCPServer already provides a complete newline-terminated protocol message.
            try self.handle.write(contentsOf: data)
        }
    }
}

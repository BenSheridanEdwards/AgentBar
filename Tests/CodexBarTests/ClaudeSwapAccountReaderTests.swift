import Foundation
import Testing
@testable import CodexBarCore

/// Compatibility APIs must refuse before examining a path or constructing a process.
struct ClaudeSwapAccountReaderTests {
    @Test(arguments: ["", "/fixture/never-execute", "/nonexistent/cswap"])
    func `retired list and switch entry points refuse without execution`(path: String) async {
        await #expect(throws: ClaudeSwapAccountReaderError.self) {
            try await ClaudeSwapAccountReader.readAccountList(executablePath: path)
        }
        await #expect(throws: ClaudeSwapAccountReaderError.self) {
            try await ClaudeSwapAccountReader.switchAccount(executablePath: path, accountNumber: 2)
        }
        #expect(await ClaudeSwapAccountReader.readVersion(executablePath: path) == nil)
    }
}

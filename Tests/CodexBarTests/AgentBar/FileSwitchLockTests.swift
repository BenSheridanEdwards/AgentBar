import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

struct FileSwitchLockTests {
    @Test func `file lock reports busy for contention`() async throws {
        let root = try self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("registry.json.lock")
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        #expect(descriptor >= 0)
        guard descriptor >= 0 else { return }
        defer { _ = close(descriptor) }
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        await #expect(throws: FileLockFailure.busy) {
            try await FileSwitchLock(fileURL: url).withLock(timeout: .milliseconds(50)) {
                Issue.record("A held descriptor must exclude the operation")
            }
        }
        #expect(flock(descriptor, LOCK_UN) == 0)
        let value = try await FileSwitchLock(fileURL: url).withLock(timeout: .milliseconds(100)) { 42 }
        #expect(value == 42)
    }

    @Test func `file lock reports unavailable for a symlink without changing switch refusals`() async throws {
        let root = try self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("registry.json.lock")
        let target = root.appendingPathComponent("target")
        let bytes = Data("private sentinel".utf8)
        try bytes.write(to: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        let lock = FileSwitchLock(fileURL: url)
        await #expect(throws: FileLockFailure.unavailable) {
            try await lock.withLock(timeout: .milliseconds(50)) {
                Issue.record("A symlink must exclude the operation")
            }
        }
        do {
            _ = try await lock.withSwitchLock(timeout: .milliseconds(50)) { () throws(SwitchRefusal) in
                Issue.record("A symlink must exclude the switch")
            }
            Issue.record("Expected lock-busy")
        } catch {
            #expect(error.code == .lockBusy)
            #expect(error.detail == "Account switch lock is unavailable")
        }
        #expect(try Data(contentsOf: target) == bytes)
    }

    @Test func `held descriptor times out and releasing permits a new owner`() async throws {
        let root = try self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("account-switch.lock")
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        #expect(descriptor >= 0)
        guard descriptor >= 0 else { return }
        defer { _ = close(descriptor) }
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        let lock = FileSwitchLock(fileURL: url)
        let clock = ContinuousClock()
        let start = clock.now
        do {
            _ = try await lock.withSwitchLock(timeout: .milliseconds(100)) { () throws(SwitchRefusal) in
                Issue.record("A held descriptor must exclude the operation")
            }
            Issue.record("Expected lock-busy")
        } catch {
            #expect(error.code == .lockBusy)
            #expect(error.detail == "Another Agent Bar switch is in progress; retry shortly")
        }
        let elapsed = start.duration(to: clock.now)
        #expect(elapsed >= .milliseconds(90))
        // Allow scheduler jitter on the shared CI host; polling itself must stay within the 100 ms budget.
        #expect(elapsed < .milliseconds(200))
        #expect(flock(descriptor, LOCK_UN) == 0)
        let value = try await lock.withSwitchLock(timeout: .milliseconds(100)) { () throws(SwitchRefusal) in 42 }
        #expect(value == 42)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(try self.mode(url) == 0o600)
        #expect(try self.mode(root) == 0o700)
    }

    @Test func `another task cannot enter a suspended transaction`() async throws {
        let root = try self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("account-switch.lock")
        let (entered, signal) = AsyncStream.makeStream(of: Bool.self)
        let (release, resume) = AsyncStream.makeStream(of: Bool.self)
        defer { resume.finish() }
        let owner = Task {
            defer { signal.finish() }
            try await FileSwitchLock(fileURL: url).withSwitchLock(timeout: .milliseconds(100)) {
                () throws(SwitchRefusal) in
                signal.yield(true)
                for await _ in release {
                    break
                }
            }
        }
        for await _ in entered {
            break
        }
        await self.expectUnavailable(FileSwitchLock(fileURL: url))
        resume.yield(true)
        try await owner.value
    }

    @Test func `same task can nest locks through separate instances`() async throws {
        let root = try self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("account-switch.lock")
        let result = try await FileSwitchLock(fileURL: url).withSwitchLock(timeout: .milliseconds(100)) {
            () throws(SwitchRefusal) in
            try await FileSwitchLock(fileURL: url).withSwitchLock(timeout: .milliseconds(100)) {
                () throws(SwitchRefusal) in 7
            }
        }
        #expect(result == 7)
    }

    @Test func `child tasks cannot inherit ownership and bypass the lock`() async throws {
        let root = try self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let lock = FileSwitchLock(fileURL: root.appendingPathComponent("account-switch.lock"))
        try await lock.withSwitchLock(timeout: .milliseconds(100)) { () throws(SwitchRefusal) in
            await Task { await self.expectUnavailable(lock) }.value
        }
    }

    @Test(arguments: ["symlink", "hardlink", "directory", "fifo"])
    func `unsafe lock entries are refused without modifying their targets`(_ kind: String) async throws {
        let root = try self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("account-switch.lock")
        let target = root.appendingPathComponent("target")
        let bytes = Data("private sentinel".utf8)
        try bytes.write(to: target)
        switch kind {
        case "symlink": try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        case "hardlink": try FileManager.default.linkItem(at: target, to: url)
        case "directory": try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        default: #expect(mkfifo(url.path, mode_t(0o600)) == 0)
        }
        await self.expectUnavailable(FileSwitchLock(fileURL: url))
        #expect(try Data(contentsOf: target) == bytes)
    }

    @Test func `symlinked parent directory is refused`() async throws {
        let root = try self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("target", isDirectory: true)
        let alias = root.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        await self.expectUnavailable(FileSwitchLock(fileURL: alias.appendingPathComponent("account-switch.lock")))
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }

    @Test func `throwing operation releases the descriptor lock`() async throws {
        let root = try self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let lock = FileSwitchLock(fileURL: root.appendingPathComponent("account-switch.lock"))
        do {
            try await lock.withSwitchLock(timeout: .milliseconds(100)) { () throws(SwitchRefusal) in
                throw SwitchRefusal(code: .adapterFailed, detail: "Synthetic failure")
            }
        } catch { #expect(error.code == .adapterFailed) }
        let succeeded = try await lock.withSwitchLock(timeout: .milliseconds(100)) {
            () throws(SwitchRefusal) in true
        }
        #expect(succeeded)
    }

    private func expectUnavailable(_ lock: FileSwitchLock) async {
        do {
            _ = try await lock.withSwitchLock(timeout: .milliseconds(50)) { () throws(SwitchRefusal) in
                Issue.record("An unsafe or busy lock must not execute its operation")
            }
            Issue.record("Expected lock-busy")
        } catch { #expect(error.code == .lockBusy) }
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("agentbar-lock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require((attributes[.posixPermissions] as? NSNumber)?.intValue)
    }
}

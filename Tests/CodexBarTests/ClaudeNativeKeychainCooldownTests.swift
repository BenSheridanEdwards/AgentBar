import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeKeychainCooldownTests {
    @Test(arguments: [0, 44, 51, 101, 128, 1, -1])
    func `security exit mapping preserves denial across consecutive background passes`(status: Int32) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = ClaudeNativeFixtureBox(0)
        let store = ClaudeNativeUsageStore(root: root)
        let start = ClaudeNativeUsageServiceTests.now
        let failure: ClaudeNativeReadError? = switch status {
        case 0: nil
        case 44: .missing
        case 51, 101, 128: .denied
        case -1: .timedOut
        default: .unreadable
        }
        func read(at age: TimeInterval) throws {
            _ = try ClaudeNativeKeychainReader(cooldownStore: store, securityRunner: { request in
                #expect(request.executable == "/usr/bin/security")
                calls.update { $0 += 1 }
                return status == -1 ? .timedOut : .exited(status, Data("fixture".utf8))
            }).read(
                username: "fixture", disabled: false, now: start.addingTimeInterval(age), loginEmail: "one@example.com")
        }
        if let failure {
            #expect(throws: failure) { try read(at: 0) }
        } else {
            try read(at: 0)
        }
        let delays: [TimeInterval] = switch failure {
        case .denied: [21600, 21600]
        case .timedOut, .unreadable: [120, 240, 480, 960, 1800, 1800]
        default: []
        }
        if delays.isEmpty {
            #expect(try store.load().keychainCooldown == nil)
            if let failure {
                #expect(throws: failure) { try read(at: 1) }
            } else {
                try read(at: 1)
            }
            #expect(calls.read() == 2)
        } else {
            var age: TimeInterval = 0
            for (index, delay) in delays.enumerated() {
                #expect(try store.load().keychainCooldown?.until == start.addingTimeInterval(age + delay))
                for passAge in [age + 1, age + delay - 0.001] {
                    let blocked: ClaudeNativeReadError = failure == .denied ? .denied : .timedOut
                    #expect(throws: blocked) { try read(at: passAge) }
                }
                #expect(calls.read() == index + 1)
                age += delay
                #expect(throws: try #require(failure)) { try read(at: age) }
                #expect(calls.read() == index + 2)
            }
        }
    }

    @Test(arguments: [ClaudeNativeReadError.timedOut, .denied])
    func `background readers persist short timeout backoff and long real denial cooldown`(
        failure: ClaudeNativeReadError) throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = ClaudeNativeFixtureBox(0)
        let start = ClaudeNativeUsageServiceTests.now
        func read(at age: TimeInterval) throws {
            _ = try ClaudeNativeKeychainReader(runner: { _ in
                calls.update { $0 += 1 }
                throw failure
            }, cooldownStore: .init(root: root)).read(
                username: "fixture", disabled: false, now: start.addingTimeInterval(age), loginEmail: "one@example.com")
        }
        #expect(throws: failure) { try read(at: 0) }
        #expect(throws: failure) { try read(at: 119.999) }
        #expect(calls.read() == 1)
        #expect(throws: failure) { try read(at: 120) }
        #expect(calls.read() == (failure == .timedOut ? 2 : 1))
        #expect(throws: failure) { try read(at: failure == .timedOut ? 359.999 : 21599.999) }
        #expect(calls.read() == (failure == .timedOut ? 2 : 1))
        #expect(throws: failure) { try read(at: failure == .timedOut ? 360 : 21600) }
        #expect(calls.read() == (failure == .timedOut ? 3 : 2))
    }

    @Test(arguments: [false, true])
    func `an unreadable login file retains the known email through a new denied reservation`(manual: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeNativeUsageStore(root: root)
        let calls = ClaudeNativeFixtureBox(0)
        let start = ClaudeNativeUsageServiceTests.now
        func reader() -> ClaudeNativeKeychainReader {
            ClaudeNativeKeychainReader(cooldownStore: store, securityRunner: { _ in
                calls.update { $0 += 1 }
                return .exited(51, Data())
            })
        }
        #expect(throws: ClaudeNativeReadError.denied) {
            try reader().read(
                username: "fixture", disabled: false, now: start, loginEmail: " ONE@example.com ")
        }
        let retry = start.addingTimeInterval(manual ? 1 : 21600)
        #expect(throws: ClaudeNativeReadError.denied) {
            try reader().read(username: "fixture", disabled: false, manual: manual, now: retry, loginEmail: nil)
        }
        #expect(try store.load().keychainCooldown?.loginEmail == "one@example.com")
        #expect(throws: ClaudeNativeReadError.denied) {
            try reader().read(
                username: "fixture", disabled: false, now: retry.addingTimeInterval(1), loginEmail: "one@example.com")
        }
        #expect(calls.read() == 2)
    }

    @Test func `an interrupted read uses doubling short reservations capped at thirty minutes`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeNativeUsageStore(root: root)
        var now = ClaudeNativeUsageServiceTests.now
        for interval in [120.0, 240, 480, 960, 1800, 1800] {
            // No completion: simulate a process killed while security was in flight.
            try store.beginKeychainRead(manual: false, now: now, loginEmail: "one@example.com")
            #expect(try store.load().keychainCooldown?.until == now.addingTimeInterval(interval))
            #expect(throws: ClaudeNativeReadError.timedOut) {
                try store.beginKeychainRead(
                    manual: false, now: now.addingTimeInterval(interval - 0.001), loginEmail: "one@example.com")
            }
            now = now.addingTimeInterval(interval)
        }
    }

    @Test(arguments: [ClaudeNativeReadError.denied, .timedOut])
    func `a new oauth email clears cooldown for a recreated background or CLI reader`(
        failure: ClaudeNativeReadError) throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeNativeUsageStore(root: root)
        let now = ClaudeNativeUsageServiceTests.now
        #expect(throws: failure) {
            _ = try ClaudeNativeKeychainReader(runner: { _ in throw failure }, cooldownStore: store).read(
                username: "fixture", disabled: false, now: now, loginEmail: "one@example.com")
        }
        let calls = ClaudeNativeFixtureBox(0)
        let reader = ClaudeNativeKeychainReader(runner: { _ in
            calls.update { $0 += 1 }
            return Data("fixture".utf8)
        }, cooldownStore: store)
        #expect(throws: failure) {
            try reader.read(username: "fixture", disabled: false, now: now, loginEmail: " ONE@example.com ")
        }
        #expect(try reader.read(
            username: "fixture", disabled: false, now: now, loginEmail: "two@example.com") == Data("fixture".utf8))
        #expect(calls.read() == 1)
        #expect(try store.load().keychainCooldown == nil)
    }
}

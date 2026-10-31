import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct ClaudeNativePresentationTests {
    static func usage(email: String, now: Date) -> UsageSnapshot {
        UsageSnapshot(
            primary: .init(usedPercent: 25, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: .init(usedPercent: 40, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            updatedAt: now,
            identity: .init(
                providerID: .claude,
                accountEmail: email,
                accountOrganization: nil,
                loginMethod: "Claude Pro"))
    }

    @Test func `all configured rows appear without a live account or usage`() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let collector = ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: .init(readFile: { _ in
                throw ClaudeNativeReadError.missing
            }))
        let rows = collector.cachedAccounts()
        #expect(rows.map(\.displayLabel) == ["Claude (CodeWalnut)", "Claude (Gmail)"])
        #expect(rows.allSatisfy { !$0.canActivate && !$0.isActive && $0.snapshot == nil })
    }

    @Test func `terminal login moves the live row and preserves both exact configured labels`() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let email = ClaudeNativeFixtureBox("bensheridanedwards@gmail.com")
        let now = ClaudeNativeUsageServiceTests.now
        let reader = ClaudeNativeLoginReader { _ in
            Data("{\"oauthAccount\":{\"emailAddress\":\"\(email.read())\"}}".utf8)
        }
        let collector = ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: reader,
            refresh: {
                .init(
                    identity: .init(email: email.read()),
                    state: .signedIn,
                    usage: Self.usage(email: email.read(), now: now),
                    attested: true)
            },
            now: { now })
        let first = await collector.refresh()
        #expect(first.first(where: \.isActive)?.displayLabel == "Claude (Gmail)")
        email.update { $0 = "ben@codewalnut.com" }
        let second = await collector.refresh()
        #expect(second.first(where: \.isActive)?.displayLabel == "Claude (CodeWalnut)")
        #expect(second.map(\.displayLabel) == ["Claude (CodeWalnut)", "Claude (Gmail)"])
        #expect(second.allSatisfy { !$0.canActivate })
        #expect(second.first { $0.displayLabel == "Claude (Gmail)" }?.snapshot == nil)
    }

    @Test func `SSH attaches app measured usage only to the same live email and account key`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeNativeUsageStore(root: root)
        let now = ClaudeNativeUsageServiceTests.now
        try store.bind(accountKey: "claude-2", binding: .init(email: "fixture@gmail.com", source: "claude-swap:2"))
        try store.save(
            email: "fixture@gmail.com",
            usage: Self.usage(email: "fixture@gmail.com", now: now),
            accountKey: "claude-2")
        let reader = ClaudeNativeLoginReader { _ in
            Data(#"{"oauthAccount":{"emailAddress":"fixture@gmail.com"}}"#.utf8)
        }
        let collector = ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path, "SSH_CONNECTION": "fixture"],
            store: store,
            reader: reader,
            now: { now.addingTimeInterval(60) })
        let activeCandidate = collector.cachedAccounts().first(where: \.isActive)
        let active = try #require(activeCandidate)
        #expect(active.displayLabel == "Claude (Gmail)")
        #expect(active.snapshot?.primary?.usedPercent == 25)
        #expect(active.snapshot?.updatedAt == now)
        #expect(!active.usesLastKnownUsage)
        let wrong = ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: store,
            reader: .init(readFile: { _ in
                Data(#"{"oauthAccount":{"emailAddress":"other@gmail.com"}}"#.utf8)
            }))
        #expect(wrong.cachedAccounts().allSatisfy { $0.snapshot == nil })
    }
}

extension ClaudeNativePresentationTests {
    @Test @MainActor
    func `unmapped live login has an honest label no policy key and privacy redaction`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let collector = ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: .init(readFile: { _ in
                Data(#"{"oauthAccount":{"emailAddress":"other@unknown.example"}}"#
                    .utf8)
            }))
        let rows = collector.cachedAccounts()
        #expect(rows.count == 3)
        let liveCandidate = rows.first(where: \.isActive)
        let live = try #require(liveCandidate)
        #expect(live.displayLabel == "Claude (other@unknown.example)")
        #expect(!live.canActivate)
        #expect(!ClaudeSwapAccountMenuDisplay.label(for: live, hidePersonalInfo: true).contains("other@"))
        let views = AccountInventoryBuilder.build(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            observations: rows.compactMap { AccountObservationMapper.map($0) })
        #expect(views.first { $0.accountKey == nil }?.label == live.displayLabel)
    }
}

extension ClaudeNativePresentationTests {
    @Test func `older refresh cannot bind or publish the previous login after a newer observation`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let email = ClaudeNativeFixtureBox("fixture@gmail.com")
        let counter = ClaudeNativeFixtureBox(0)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let store = ClaudeNativeUsageStore(root: root)
        let now = ClaudeNativeUsageServiceTests.now
        let collector = ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: store,
            reader: .init(readFile: { _ in
                Data("{\"oauthAccount\":{\"emailAddress\":\"\(email.read())\"}}"
                    .utf8)
            }),
            refresh: {
                let first = counter
                    .update { value -> Bool in value += 1; return value == 1 }
                if first {
                    started.continuation.yield(())
                    for await _ in release.stream {
                        break
                    }
                }
                let measuredEmail = first ? "fixture@gmail.com" : "fixture@codewalnut.com"
                return .init(
                    identity: .init(email: measuredEmail),
                    state: .signedIn,
                    usage: Self.usage(email: measuredEmail, now: now),
                    attested: true)
            },
            now: { now })
        let older = Task { await collector.refresh() }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        email.update { $0 = "fixture@codewalnut.com" }
        let newer = await collector.refresh()
        release.continuation.yield(())
        let oldResult = await older.value
        release.continuation.finish()
        started.continuation.finish()
        #expect(newer.first(where: \.isActive)?.displayLabel == "Claude (CodeWalnut)")
        #expect(oldResult.first(where: \.isActive)?.displayLabel != "Claude (Gmail)")
        #expect(try store.load().bindings["claude-1"]?.email == "fixture@codewalnut.com")
        #expect(try store.load().bindings["claude-2"] == nil)
    }
}

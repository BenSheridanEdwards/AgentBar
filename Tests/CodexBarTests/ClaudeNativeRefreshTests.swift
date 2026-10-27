import AgentBarBridge
import AgentBarKit
import AppKit
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct ClaudeNativeRefreshTests {
    private func store(root: URL, legacyMode: String = "disabled") throws -> UsageStore {
        var provider = ProviderConfig(id: .claude, enabled: true)
        provider.claudeSwapEnabled = legacyMode != "disabled"
        provider.claudeSwapExecutablePath = "/fixture/never-execute"
        provider.claudeSwapSource = legacyMode == "tcr" ? "tcr" : "claude-swap"
        var config = CodexBarConfig(providers: [provider])
        try config.setOpaqueSection("accounts", data: JSONEncoder().encode(ClaudeNativeAccountBindingTests.mappings))
        let settings = testSettingsStore(
            suiteName: "ClaudeNativeRefreshTests",
            userDefaults: InMemoryUserDefaults(),
            config: config)
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.costUsageEnabled = false
        let store = UsageStore(
            fetcher: .init(environment: ["HOME": root.path]),
            browserDetection: .init(homeDirectory: root.path),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: ["HOME": root.path])
        store._test_widgetSnapshotSaveOverride = { _ in }
        return store
    }

    @Test(arguments: ["enabled", "disabled", "tcr"])
    func `app refresh publishes terminal login regardless of legacy adapter settings`(legacyMode: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root, legacyMode: legacyMode)
        let now = ClaudeNativeUsageServiceTests.now
        let reader = ClaudeNativeUsageServiceTests.reader
        store.claudeNativeCollectorOverride = ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: reader,
            refresh: { .init(
                identity: .init(email: "fixture@gmail.com"),
                state: .signedIn,
                usage: ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: now),
                attested: true) },
            now: { now })
        await ProviderInteractionContext.$current.withValue(.userInitiated) {
            await store.refreshClaudeSwapAccounts()
        }
        #expect(store.claudeSwapAccountSnapshots.first { $0.isActive }?.displayLabel == "Claude (Gmail)")
        #expect(store.snapshot(for: .claude)?.identity?.accountEmail == "fixture@gmail.com")
        #expect(store.snapshot(for: .claude)?.updatedAt == now)
        #expect(store.claudeSwapAccountSnapshots.allSatisfy { !$0.canActivate })
        #expect(NSApplication.shared.activationPolicy() != .regular)
    }

    @Test func `app manual refresh discovers identity during backoff and retains the measured age`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        let now = ClaudeNativeUsageServiceTests.now
        let nativeStore = ClaudeNativeUsageStore(root: root)
        try nativeStore.bind(
            accountKey: "claude-2",
            binding: .init(email: "fixture@gmail.com", source: "claude-swap:2"))
        try nativeStore.save(
            email: "fixture@gmail.com",
            usage: ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: now),
            accountKey: "claude-2")
        let deadline = now.addingTimeInterval(300)
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: nativeStore,
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: { .init(
                identity: .init(email: "fixture@gmail.com"),
                state: .signedIn,
                retryAt: deadline) },
            now: { now.addingTimeInterval(60) })
        await ProviderInteractionContext.$current.withValue(.userInitiated) {
            await store.refreshClaudeSwapAccounts()
        }
        let live = store.claudeSwapAccountSnapshots.first { $0.isActive }
        #expect(live?.displayLabel == "Claude (Gmail)")
        #expect(live?.snapshot?.updatedAt == now)
        #expect(live?.usesLastKnownUsage == true)
        #expect(live?.usageRetryAt == deadline)
        #expect(store.claudeSwapMenuBarSnapshotOverride(for: .claude) == nil)
    }
}

extension ClaudeNativeRefreshTests {
    @Test func `manual refresh joins an in flight pass and discovery does not cancel its probe`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let calls = ClaudeNativeFixtureBox(0)
        let contexts = ClaudeNativeFixtureBox<[Bool]>([])
        let keychainCalls = ClaudeNativeFixtureBox(0)
        let cancelled = ClaudeNativeFixtureBox(false)
        let now = ClaudeNativeUsageServiceTests.now
        let nativeStore = ClaudeNativeUsageStore(root: root)
        let keychain = ClaudeNativeKeychainReader(runner: { _ in
            let call = keychainCalls.update { value in value += 1; return value }
            if call == 1 { throw ClaudeNativeReadError.denied }
            return Data("fixture".utf8)
        }, cooldownStore: nativeStore)
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: nativeStore,
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: {
                calls.update { $0 += 1 }
                let manual = ProviderInteractionContext.current == .userInitiated
                contexts.update { $0.append(manual) }
                if !manual {
                    started.continuation.yield(())
                    for await _ in release.stream {
                        break
                    }
                }
                cancelled.update { $0 = $0 || Task.isCancelled }
                do {
                    _ = try keychain.read(
                        username: "fixture", disabled: false, manual: manual, now: now, loginEmail: "fixture@gmail.com")
                } catch {
                    return .init(
                        identity: .init(email: "fixture@gmail.com"),
                        state: .signedIn,
                        issue: error as? ClaudeNativeReadError)
                }
                return .init(
                    identity: .init(email: "fixture@gmail.com"),
                    state: .signedIn,
                    usage: ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: now),
                    attested: true)
            }, now: { now })
        store.settings.refreshFrequency = .fifteenMinutes
        store.scheduleClaudeSwapAccountRefresh()
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        store.scheduleClaudeSwapAccountRefresh()
        func refreshManually() async {
            await ProviderInteractionContext.$current.withValue(.userInitiated) {
                await store.refreshClaudeSwapAccounts()
            }
        }
        let manual = Task { await refreshManually() }
        let secondManual = Task { await refreshManually() }
        for _ in 0..<20 {
            await Task.yield()
        }
        release.continuation.finish()
        await manual.value
        await secondManual.value
        await store.claudeSwapRefreshTask?.value
        started.continuation.finish()
        #expect(calls.read() == 2)
        #expect(contexts.read() == [false, true])
        #expect(keychainCalls.read() == 2)
        #expect(try nativeStore.load().keychainCooldown == nil)
        #expect(!cancelled.read())
        #expect(store.snapshot(for: .claude)?.updatedAt == now)
    }
}

extension ClaudeNativeRefreshTests {
    @Test func `discovery publishes a new identity while the existing probe completes uncancelled`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        store.settings.refreshFrequency = .oneMinute
        let email = ClaudeNativeFixtureBox("fixture@gmail.com")
        let reader = ClaudeNativeLoginReader { _ in
            Data("{\"oauthAccount\":{\"emailAddress\":\"\(email.read())\"}}".utf8)
        }
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let calls = ClaudeNativeFixtureBox(0)
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: reader,
            refresh: {
                calls.update { $0 += 1 }
                started.continuation.yield(())
                for await _ in release.stream {
                    break
                }
                #expect(!Task.isCancelled)
                return .init(identity: .init(email: "fixture@gmail.com"), state: .signedIn)
            })
        store.scheduleClaudeSwapAccountRefresh()
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        email.update { $0 = "new@example.com" }
        store.scheduleClaudeSwapAccountRefresh()
        #expect(store.claudeSwapAccountSnapshots.first { $0.isActive }?.accountEmail == "new@example.com")
        release.continuation.finish()
        await store.claudeSwapRefreshTask?.value
        started.continuation.finish()
        #expect(calls.read() == 1)
        #expect(store.claudeSwapAccountSnapshots.first { $0.isActive }?.accountEmail == "new@example.com")
    }

    @Test func `app manual only discovery reads identity without starting usage refresh`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: { Issue.record("Manual-only discovery cannot read credentials or HTTP")
                return .init(identity: nil, state: .unavailable)
            })
        store.scheduleClaudeSwapAccountRefresh()
        await store.claudeSwapRefreshTask?.value
        #expect(store.claudeSwapAccountSnapshots.first { $0.isActive }?.accountEmail == "fixture@gmail.com")
    }
}

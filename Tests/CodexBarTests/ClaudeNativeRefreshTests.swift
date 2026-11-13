import AgentBarBridge
import AgentBarKit
import AppKit
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct ClaudeNativeRefreshTests {
    private func store(
        root: URL,
        legacyMode: String = "disabled",
        notifier: any SessionQuotaNotifying = SessionQuotaNotifier()) throws -> UsageStore
    {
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
            sessionQuotaNotifier: notifier,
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

extension ClaudeNativeRefreshTests {
    @Test(arguments: [false, true])
    func `selected token account routes through the app pipeline without native collection`(
        malformed: Bool) async throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        store.settings.addTokenAccount(
            provider: .claude,
            label: "Selected",
            token: malformed ? "Cookie:" : "Bearer sk-ant-oat-selected-token")
        let account = try #require(store.settings.effectiveSelectedTokenAccount(for: .claude))
        let nativeReads = ClaudeNativeFixtureBox(0)
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: .init(readFile: { _ in
                nativeReads.update { $0 += 1 }
                throw ClaudeNativeReadError.missing
            }),
            refresh: {
                nativeReads.update { $0 += 1 }
                return .init(identity: nil, state: .unavailable)
            })
        self.seedAmbientRows(store)
        let prior = ClaudeNativePresentationTests.usage(email: "selected@example.com", now: Date())
        store.snapshots[.claude] = prior
        store.lastKnownResetSnapshots[.claude] = prior
        store.cacheTokenAccountSnapshot(provider: .claude, account: account, snapshot: prior, sourceLabel: "oauth")
        var pipelineCalls = 0
        if !malformed {
            store._test_providerFetchOutcomeOverride = { provider in
                pipelineCalls += 1
                let context = store.makeFetchContext(provider: provider, override: nil)
                #expect(context.selectedTokenAccountID == account.id)
                #expect(context.env[ClaudeOAuthCredentialsStore.environmentTokenKey] == "sk-ant-oat-selected-token")
                let strategies = await ProviderDescriptorRegistry.descriptor(for: provider)
                    .fetchPlan.pipeline.resolveStrategies(context)
                #expect(strategies.map(\.id) == ["claude.oauth"])
                return ProviderFetchOutcome(
                    result: .success(.init(
                        usage: ClaudeNativePresentationTests.usage(email: "selected@example.com", now: Date()),
                        credits: nil,
                        dashboard: nil,
                        sourceLabel: "oauth",
                        strategyID: "claude.oauth",
                        strategyKind: .oauth)),
                    attempts: [])
            }
        }
        try await self.withinDeadline { await store.refreshProvider(.claude) }
        #expect(nativeReads.read() == 0)
        #expect(store.claudeSwapAccountSnapshots.isEmpty)
        if malformed {
            #expect(store.errors[.claude] != nil)
            #expect(store.snapshot(for: .claude) == nil)
            #expect(store.presentationSnapshot(for: .claude) == nil)
            #expect(store.lastFetchAttempts[.claude]?.isEmpty == true)
        } else {
            #expect(pipelineCalls == 1)
            #expect(store.snapshot(for: .claude)?.accountEmail(for: .claude) == "selected@example.com")
            #expect(store.lastSourceLabels[.claude] == "oauth")
        }
    }

    private final class QuotaNotifier: SessionQuotaNotifying {
        var thresholds: [Int] = []

        func post(transition _: SessionQuotaTransition, provider _: UsageProvider, badge _: NSNumber?) {}

        func postQuotaWarning(
            event: QuotaWarningEvent,
            provider _: UsageProvider,
            soundEnabled _: Bool,
            onScreenAlertEnabled _: Bool)
        {
            self.thresholds.append(event.threshold)
        }
    }

    @Test func `native quota warning is scoped deduplicated and excludes last known usage`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let notifier = QuotaNotifier()
        let store = try self.store(root: root, notifier: notifier)
        store.settings.quotaWarningNotificationsEnabled = true
        store.settings.quotaWarningThresholds = [50, 20]
        store.settings.setQuotaWarningWindowEnabled(.session, enabled: true)
        store.settings.setQuotaWarningWindowEnabled(.weekly, enabled: false)
        store.settings.sessionQuotaNotificationsEnabled = false
        store.settings.predictivePaceWarningNotificationsEnabled = false
        let now = Date()
        let stale = ClaudeNativeFixtureBox(false)
        let clock = ClaudeNativeFixtureBox(now)
        let nativeStore = ClaudeNativeUsageStore(root: root)
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: nativeStore,
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: {
                .init(
                    identity: .init(email: "fixture@gmail.com"),
                    state: .signedIn,
                    usage: stale.read() ? nil : UsageSnapshot(
                        primary: .init(usedPercent: 60, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                        secondary: nil,
                        updatedAt: now,
                        identity: .init(
                            providerID: .claude,
                            accountEmail: "fixture@gmail.com",
                            accountOrganization: nil,
                            loginMethod: nil)),
                    attested: !stale.read())
            },
            now: { clock.read() })
        try await ProviderInteractionContext.$current.withValue(.userInitiated) {
            await store.refreshClaudeSwapAccounts()
            let activeRow = store.claudeSwapAccountSnapshots.first { $0.isActive }
            let active = try #require(activeRow)
            #expect(active.localLoginState == .signedIn)
            #expect(!active.usesLastKnownUsage)
            let historyKey = try #require(active.historyAccountKey)
            let key = UsageStore.QuotaWarningStateKey(
                provider: .claude,
                window: .session,
                accountDiscriminator: "claude-account:\(historyKey)",
                windowID: nil)
            #expect(notifier.thresholds == [50])
            #expect(store.quotaWarningState[key]?.firedThresholds == [50])
            await store.refreshClaudeSwapAccounts()
            #expect(notifier.thresholds == [50])
            stale.update { $0 = true }
            clock.update { $0 = now.addingTimeInterval(3600) }
            store.quotaWarningState.removeAll()
            await store.refreshClaudeSwapAccounts()
            #expect(store.claudeSwapAccountSnapshots.first(where: \.isActive)?.usesLastKnownUsage == true)
            #expect(notifier.thresholds == [50])
            #expect(store.quotaWarningState.isEmpty)
        }
    }
}

extension ClaudeNativeRefreshTests {
    @Test(arguments: [false, true])
    func `repeated timeouts start one collector and completion permits restart`(manual: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        store.settings.refreshFrequency = .oneMinute
        store.claudeNativeRefreshTimeoutSeconds = 0.1
        let started = AsyncStream<Void>.makeStream()
        defer { started.continuation.finish() }
        let clock = ClaudeNativeFixtureBox(ClaudeNativeUsageServiceTests.now)
        let calls = ClaudeNativeFixtureBox(0)
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: {
                calls.update { $0 += 1 }
                started.continuation.yield(())
                await withCheckedContinuation { continuation in
                    Task {
                        for await _ in release.stream {
                            break
                        }
                        continuation.resume()
                    }
                }
                return .init(identity: .init(email: "fixture@gmail.com"), state: .signedIn)
            }, now: { clock.read() })
        // Expire a short injected deadline while the noncooperative read stays alive.
        let first = Task { await store.refreshClaudeSwapAccounts() }
        try await self.withinDeadline {
            var iterator = started.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        try await self.withinDeadline { await first.value }
        for _ in 0..<3 {
            clock.update { $0 = $0.addingTimeInterval(180) }
            try await self.withinDeadline {
                await ProviderInteractionContext.$current.withValue(manual ? .userInitiated : .background) {
                    await store.refreshClaudeSwapAccounts()
                }
            }
            #expect(calls.read() == 1)
            #expect(store.claudeSwapAccountSnapshots.first { $0.isActive }?.accountEmail == "fixture@gmail.com")
        }
        let collection = try #require(store.claudeNativeCollectorTask)
        release.continuation.finish()
        try await self.withinDeadline { _ = await collection.value }
        clock.update { $0 = $0.addingTimeInterval(180) }
        try await self.withinDeadline {
            await ProviderInteractionContext.$current.withValue(.userInitiated) {
                await store.refreshClaudeSwapAccounts()
            }
        }
        #expect(calls.read() == 2)
    }

    @Test func `native timeout after token selection clears ambient rows`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        store.settings.refreshFrequency = .oneMinute
        store.claudeNativeRefreshTimeoutSeconds = 0.2
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        defer {
            started.continuation.finish()
            release.continuation.finish()
        }
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: {
                await withCheckedContinuation { continuation in
                    started.continuation.yield(())
                    Task {
                        for await _ in release.stream {
                            break
                        }
                        continuation.resume()
                    }
                }
                return .init(identity: .init(email: "fixture@gmail.com"), state: .signedIn)
            })
        let refresh = Task { await store.refreshClaudeSwapAccounts() }
        try await self.withinDeadline {
            var iterator = started.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        let collection = try #require(store.claudeNativeCollectorTask)
        store.settings.addTokenAccount(provider: .claude, label: "Selected", token: "sk-ant-oat-fixture")
        self.seedAmbientRows(store)
        let selected = ClaudeNativePresentationTests.usage(email: "selected@example.com", now: Date())
        store.snapshots[.claude] = selected
        try await self.withinDeadline { await refresh.value }
        #expect(store.claudeSwapAccountSnapshots.isEmpty)
        #expect(store.snapshot(for: .claude)?.accountEmail(for: .claude) == "selected@example.com")
        release.continuation.finish()
        try await self.withinDeadline { _ = await collection.value }
        #expect(store.claudeSwapAccountSnapshots.isEmpty)
    }

    private func seedAmbientRows(_ store: UsageStore) {
        let snapshot = ClaudeNativePresentationTests.usage(email: "ambient@example.com", now: Date())
        store.claudeSwapAccountSnapshots = [.init(
            id: .init(source: "claude-swap", opaqueID: "ambient"),
            provider: .claude,
            displayLabel: "Ambient",
            accountEmail: "ambient@example.com",
            isActive: true,
            snapshot: snapshot,
            error: nil,
            sourceLabel: "Claude Code")]
        store.snapshots[.claude] = snapshot
    }

    private func withinDeadline(_ action: @escaping @MainActor () async -> Void) async throws {
        var finished = false
        let task = Task { @MainActor in
            await action()
            finished = true
        }
        defer { task.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !finished {
            try #require(ContinuousClock.now < deadline, "Refresh did not finish")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func `native to selected hides ambient rows and switching back resumes native reads`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root, legacyMode: "enabled")
        self.seedAmbientRows(store)
        let reads = ClaudeNativeFixtureBox(0)
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: .init(readFile: { _ in
                reads.update { $0 += 1 }
                return Data(#"{"oauthAccount":{"emailAddress":"fixture@gmail.com"}}"#.utf8)
            }), refresh: {
                reads.update { $0 += 1 }
                return .init(identity: .init(email: "fixture@gmail.com"), state: .signedIn)
            })
        #expect(store.claudeSwapMenuBarSnapshotOverride(for: .claude) != nil)
        store.settings.addTokenAccount(provider: .claude, label: "Selected", token: "sk-ant-oat-fixture")
        let selected = try #require(store.settings.effectiveSelectedTokenAccount(for: .claude))
        #expect(store.claudeSwapMenuBarSnapshotOverride(for: .claude) == nil)
        store.scheduleClaudeSwapAccountRefresh()
        try await self.withinDeadline { await store.refreshClaudeSwapAccounts() }
        #expect(store.claudeSwapAccountSnapshots.isEmpty)
        #expect(reads.read() == 0)
        store.settings.removeTokenAccount(provider: .claude, accountID: selected.id)
        try await self.withinDeadline { await store.refreshClaudeSwapAccounts() }
        #expect(reads.read() > 0)
        #expect(store.claudeSwapAccountSnapshots.first { $0.isActive }?.accountEmail == "fixture@gmail.com")
    }

    @Test func `selection immediately hides native presentation and sync rows`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        self.seedAmbientRows(store)
        store.settings.mergedOverviewAllAccounts = true
        #expect(!store.claudeSwapPresentationAccounts.isEmpty)
        #expect(!store.claudeSwapVisibleAccountSnapshots.isEmpty)
        store.settings.addTokenAccount(provider: .claude, label: "Selected", token: "sk-ant-oat-fixture")
        // Leave native storage populated to exercise readers before the next refresh.
        #expect(!store.claudeSwapAccountSnapshots.isEmpty)
        #expect(store.claudeSwapPresentationAccounts.isEmpty)
        #expect(store.claudeSwapVisibleAccountSnapshots.isEmpty)
        #expect(store.mergedOverviewRows(for: [.claude]).allSatisfy { $0.accountID != "claude-swap:ambient" })
        #expect(store.snapshots[.claude] == nil)
        #expect(store.lastKnownResetSnapshots[.claude] == nil)
        #expect(store.errors[.claude] == nil)
        #expect(store.mergedOverviewRows(for: [.claude]).allSatisfy { $0.model?.metrics.isEmpty != false })
        #expect(store.cloudSyncAccountSnapshots().isEmpty)
        #expect(!store.cloudSyncLocalAccountKeys(for: .claude)
            .contains(AccountSnapshotSyncPayload.accountKey(for: "claude-swap:ambient")))
    }

    @Test func `selected fan out cancellation retains only its own cached snapshot without error`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        store.settings.addTokenAccount(provider: .claude, label: "Selected", token: "sk-ant-oat-fixture")
        let selected = try #require(store.settings.effectiveSelectedTokenAccount(for: .claude))
        let prior = ClaudeNativePresentationTests.usage(email: "selected@example.com", now: Date())
        store.cacheTokenAccountSnapshot(provider: .claude, account: selected, snapshot: prior, sourceLabel: "oauth")
        let base = try #require(store.providerSpecs[.claude])
        let descriptor = ProviderDescriptor(
            id: .claude,
            metadata: base.descriptor.metadata,
            branding: base.descriptor.branding,
            tokenCost: base.descriptor.tokenCost,
            fetchPlan: ProviderFetchPlan(sourceModes: [.oauth], pipeline: ProviderFetchPipeline { _ in
                [SelectedClaudeFailureStrategy(selectedID: selected.id, rateLimited: false, cancelled: true)]
            }), cli: base.descriptor.cli)
        store.providerSpecs[.claude] = ProviderSpec(
            style: base.style,
            isEnabled: base.isEnabled,
            descriptor: descriptor,
            makeFetchContext: base.makeFetchContext)
        store.settings.addTokenAccount(provider: .claude, label: "Other", token: "sk-ant-oat-other")
        store.settings.setActiveTokenAccountIndex(0, for: .claude)
        try await self.withinDeadline {
            await store.refreshTokenAccounts(
                provider: .claude,
                accounts: store.tokenAccounts(for: .claude),
                sleep: { _ in })
        }
        let selectedRow = store.accountSnapshots[.claude]?.first { $0.account.id == selected.id }
        let retained = try #require(selectedRow)
        #expect(retained.snapshot?.updatedAt == prior.updatedAt)
        #expect(retained.snapshot?.accountEmail(for: .claude) == "selected@example.com")
        #expect(retained.error == nil)
        #expect(store.errors[.claude] == nil)
        #expect(store.snapshot(for: .claude)?.accountEmail(for: .claude) == "selected@example.com")
    }

    @Test func `native pass finishing after selection cannot publish ambient usage or history`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        store.settings.historicalTrackingEnabled = true
        store.planUtilizationHistoryLoaded = true
        let started = ClaudeNativeFixtureBox(false)
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: {
                started.update { $0 = true }
                for await _ in release.stream {
                    break
                }
                return .init(
                    identity: .init(email: "fixture@gmail.com"),
                    state: .signedIn,
                    usage: ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: Date()),
                    attested: true)
            })
        let task = Task { @MainActor in
            await ProviderInteractionContext.$current.withValue(.userInitiated) {
                await store.refreshClaudeSwapAccounts()
            }
        }
        defer { task.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !started.read() {
            try #require(ContinuousClock.now < deadline, "Native fixture never started")
            try await Task.sleep(for: .milliseconds(10))
        }
        self.seedAmbientRows(store)
        store.settings.addTokenAccount(provider: .claude, label: "Selected", token: "sk-ant-oat-fixture")
        let selectedSnapshot = ClaudeNativePresentationTests.usage(email: "selected@example.com", now: Date())
        store.snapshots[.claude] = selectedSnapshot
        let historyRevision = store.planUtilizationHistoryRevision
        release.continuation.finish()
        try await self.withinDeadline { await task.value }
        #expect(store.claudeSwapAccountSnapshots.isEmpty)
        #expect(store.claudeSwapMenuBarSnapshotOverride(for: .claude) == nil)
        #expect(store.snapshot(for: .claude)?.accountEmail(for: .claude) == "selected@example.com")
        #expect(store.planUtilizationHistoryRevision == historyRevision)
    }

    @Test(arguments: [false, true])
    func `selected fan out failure clears cached usage and cannot reactivate it`(rateLimited: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        store.settings.addTokenAccount(provider: .claude, label: "Selected", token: "sk-ant-oat-fixture")
        let selected = try #require(store.settings.effectiveSelectedTokenAccount(for: .claude))
        let prior = ClaudeNativePresentationTests.usage(email: "selected@example.com", now: Date())
        store.snapshots[.claude] = prior
        store.lastKnownResetSnapshots[.claude] = prior
        store.cacheTokenAccountSnapshot(provider: .claude, account: selected, snapshot: prior, sourceLabel: "oauth")
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 4200,
                sessionCostUSD: 1,
                last30DaysTokens: 42000,
                last30DaysCostUSD: 10,
                daily: [],
                updatedAt: Date()),
            provider: .claude)
        store.persistWidgetSnapshot(reason: "selected-account-before-failure")
        #expect(store.lastQueuedWidgetSnapshot?.entries.contains { $0.provider == .claude } == true)
        let base = try #require(store.providerSpecs[.claude])
        let descriptor = ProviderDescriptor(
            id: .claude,
            metadata: base.descriptor.metadata,
            branding: base.descriptor.branding,
            tokenCost: base.descriptor.tokenCost,
            fetchPlan: ProviderFetchPlan(sourceModes: [.oauth], pipeline: ProviderFetchPipeline { _ in
                [SelectedClaudeFailureStrategy(selectedID: selected.id, rateLimited: rateLimited)]
            }), cli: base.descriptor.cli)
        store.providerSpecs[.claude] = ProviderSpec(
            style: base.style,
            isEnabled: base.isEnabled,
            descriptor: descriptor,
            makeFetchContext: base.makeFetchContext)
        store.settings.addTokenAccount(provider: .claude, label: "Other", token: "sk-ant-oat-other")
        store.settings.setActiveTokenAccountIndex(0, for: .claude)
        try await self.withinDeadline {
            await store.refreshTokenAccounts(
                provider: .claude,
                accounts: store.tokenAccounts(for: .claude),
                sleep: { _ in })
        }
        store.activateCachedTokenAccountSnapshot(provider: .claude, accountID: selected.id)
        #expect(store.snapshot(for: .claude) == nil)
        #expect(store.presentationSnapshot(for: .claude) == nil)
        #expect(store.lastKnownResetSnapshots[.claude] == nil)
        #expect(store.errors[.claude] != nil)
        let selectedRow = store.accountSnapshots[.claude]?.first { $0.account.id == selected.id }
        let failed = try #require(selectedRow)
        #expect(failed.snapshot == nil)
        #expect(failed.error != nil)
        let otherRow = store.accountSnapshots[.claude]?.first { $0.account.id != selected.id }
        #expect(otherRow?.snapshot?.accountEmail(for: .claude) == "other@example.com")
        #expect(otherRow?.error == nil)
        #expect((store.currentClaudeUsageRetryAt() != nil) == rateLimited)
        #expect(store.tokenSnapshot(for: .claude) == nil)
        store.persistWidgetSnapshot(reason: "selected-account-after-failure")
        #expect(store.lastQueuedWidgetSnapshot?.entries.contains { $0.provider == .claude } == false)
        #expect(store.widgetUsagePreservationBlockedProviders.contains(.claude))
        #expect(store.lastWidgetSourceSnapshots[.claude] == nil)
        #expect(store.invalidatedQueuedWidgetProviders.contains(.claude))
    }
}

private struct SelectedClaudeFailureStrategy: ProviderFetchStrategy {
    let id = "fixture.selected-failure"
    let kind: ProviderFetchKind = .oauth
    let selectedID: UUID
    let rateLimited: Bool
    var cancelled: Bool = false

    func isAvailable(_: ProviderFetchContext) async -> Bool { true }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        if context.selectedTokenAccountID != self.selectedID {
            return .init(
                usage: ClaudeNativePresentationTests.usage(email: "other@example.com", now: Date()),
                credits: nil,
                dashboard: nil,
                sourceLabel: "oauth",
                strategyID: self.id,
                strategyKind: .oauth)
        }
        if self.cancelled { throw CancellationError() }
        if self.rateLimited {
            throw ClaudeOAuthFetchError.rateLimited(retryAfter: Date().addingTimeInterval(60))
        }
        throw URLError(.networkConnectionLost)
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool { false }
}

extension ClaudeNativeRefreshTests {
    @Test func `a fetch outcome override still exercises the injected native collector`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        let calls = ClaudeNativeFixtureBox(0)
        store._test_providerFetchOutcomeOverride = { _ in
            ProviderFetchOutcome(result: .failure(CancellationError()), attempts: [])
        }
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: {
                calls.update { $0 += 1 }
                return .init(identity: .init(email: "fixture@gmail.com"), state: .signedIn)
            })
        await ProviderInteractionContext.$current.withValue(.userInitiated) {
            await store.refreshClaudeSwapAccounts()
        }
        #expect(calls.read() == 1)
    }
}

extension ClaudeNativeRefreshTests {
    @Test(arguments: [false, true])
    func `selected cancellation without a prior shows no login line`(cancelled: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        store.settings.addTokenAccount(provider: .claude, label: "Selected", token: "sk-ant-oat-fixture")
        store._test_providerFetchOutcomeOverride = { _ in
            let error: Error = cancelled ? CancellationError() : URLError(.networkConnectionLost)
            return ProviderFetchOutcome(result: .failure(error), attempts: [])
        }
        await store.refreshProvider(.claude)
        #expect(store.snapshot(for: .claude) == nil)
        #expect((store.errors[.claude] == nil) == cancelled)
        if !cancelled {
            let selected = try #require(store.settings.effectiveSelectedTokenAccount(for: .claude))
            let row = try #require(store.accountSnapshots[.claude]?.first { $0.account.id == selected.id })
            #expect(row.error == URLError(.networkConnectionLost).localizedDescription)
            #expect(row.snapshot == nil)
        }
    }
}

extension ClaudeNativeRefreshTests {
    @Test(arguments: [false, true])
    func `ambient timeout preserves cached rows unless an account is selected`(select: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        store.claudeNativeRefreshTimeoutSeconds = 0.05
        let native = ClaudeNativeUsageStore(root: root)
        let now = ClaudeNativeUsageServiceTests.now
        try native.bind(accountKey: "claude-2", binding: .init(email: "fixture@gmail.com", source: "claude-swap:2"))
        try native.save(
            email: "fixture@gmail.com",
            usage: ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: now),
            accountKey: "claude-2")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let started = ClaudeNativeFixtureBox(false)
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: native,
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: {
                started.update { $0 = true }
                for await _ in release.stream {
                    break
                }
                return .init(identity: .init(email: "fixture@gmail.com"), state: .signedIn)
            }, now: { now.addingTimeInterval(120) })
        let task = Task {
            await ProviderInteractionContext.$current.withValue(.userInitiated) {
                await store.refreshClaudeSwapAccounts()
            }
        }
        defer { task.cancel() }
        try await self.withinDeadline {
            while !started.read() {
                await Task.yield()
            }
        }
        if select {
            store.settings.addTokenAccount(provider: .claude, label: "Selected", token: "sk-ant-oat-fixture")
        }
        try await self.withinDeadline { await task.value }
        if select {
            #expect(store.claudeSwapAccountSnapshots.isEmpty)
            #expect(store.snapshot(for: .claude) == nil)
        } else {
            #expect(store.claudeSwapAccountSnapshots.contains { $0.snapshot?.updatedAt == now })
        }
    }
}

extension ClaudeNativeRefreshTests {
    @Test func `a stale generation cancellation does not restore`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        store.settings.setCookieSource(.manual, provider: .claude)
        store.settings.addTokenAccount(provider: .claude, label: "Selected", token: "sk-ant-oat-fixture")
        let selected = try #require(store.settings.effectiveSelectedTokenAccount(for: .claude))
        let prior = ClaudeNativePresentationTests.usage(email: "selected@example.com", now: Date())
        store.cacheTokenAccountSnapshot(provider: .claude, account: selected, snapshot: prior, sourceLabel: "oauth")
        let cached = try #require(store.accountSnapshots[.claude]?.first { $0.account.id == selected.id })
        #expect(cached.snapshot?.updatedAt == prior.updatedAt)

        // Exercise the failure-publication seam directly: the outer refresh path has an earlier generation guard.
        // First prove that this exact prior result reaches restoration; then change generation during the fetch.
        for stale in [false, true] {
            let request = store.providerRefreshCoordinator.beginReplacingRequest(for: .claude)
            store.providerRefreshPublicationContexts[.claude] = .init(
                generation: request.generation,
                enablementRevision: store.settings.providerEnablementRevision(for: .claude),
                configRevision: store.settings.providerConfigRevision(for: .claude),
                tokenCostScopeSignature: nil,
                allowDisabled: false)
            let context = UsageStore.ProviderRefreshOutcomeContext(
                generation: request.generation,
                includesCredits: false,
                claudeUsesConsumerAutoPipeline: false,
                codexExpectedGuard: nil,
                tokenAccount: selected,
                priorTokenAccountSnapshot: cached,
                codexLimitResetOwnerKey: nil,
                claudeOAuthHistoryPersistentRefHash: nil,
                claudeOAuthActiveAccountObservation: .changed)
            let fetch: @MainActor () async -> Error = {
                store.snapshots[.claude] = nil
                if stale { store.providerRefreshCoordinator.invalidateRequests(for: .claude) }
                return CancellationError()
            }
            let error = await fetch()
            await store.applyProviderRefreshFailure(provider: .claude, error: error, attempts: [], context: context)
            #expect((store.snapshot(for: .claude)?.updatedAt == prior.updatedAt) == !stale)
        }
    }
}

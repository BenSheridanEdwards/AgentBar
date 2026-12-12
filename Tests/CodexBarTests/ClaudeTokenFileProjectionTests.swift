import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct ClaudeTokenFileProjectionTests {
    @Test @MainActor
    func `upgrade projects both accounts with neutral cards and real quotas`() async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let now = ClaudeTokenFileUsageTests.now
        let stateRoot = fixture.root.appendingPathComponent("state")
        let native = ClaudeNativeUsageStore(root: stateRoot)
        try native.bind(
            accountKey: "claude-2",
            binding: .init(
                email: "fixture@gmail.com",
                source: "claude-swap:2"))
        try native.save(
            email: "fixture@gmail.com",
            usage: ClaudeNativePresentationTests.usage(
                email: "fixture@gmail.com",
                now: now),
            accountKey: "claude-2")
        let forbidden = "Re-login required. Re-authenticate this account in claude-swap."
        let old = ClaudeNativeAccountBindingTests.mappings.map { mapping in
            ProviderAccountUsageSnapshot(
                id: .init(
                    source: mapping.source.kind.rawValue,
                    opaqueID: mapping.source.id),
                provider: .claude,
                displayLabel: mapping.label,
                accountEmail: mapping.source.id == "2" ? "fixture@gmail.com" : "fixture@codewalnut.com",
                isActive: false,
                snapshot: ClaudeNativePresentationTests.usage(
                    email: mapping.source.id == "2" ? "fixture@gmail.com" : "fixture@codewalnut.com",
                    now: now.addingTimeInterval(-7200)),
                error: forbidden,
                sourceLabel: "claude-swap")
        }
        let cacheURL = stateRoot.appendingPathComponent("claude-swap-retained-usage.json")
        let oldData = try #require(ClaudeSwapRetainedUsageStore.encode(old))
        var records = try #require(JSONSerialization.jsonObject(with: oldData) as? [[String: Any]])
        for index in records.indices {
            records[index]["error"] = forbidden
        }
        try JSONSerialization.data(withJSONObject: records).write(to: cacheURL)
        let calls = ClaudeNativeFixtureBox(0)
        for mapping in ClaudeNativeAccountBindingTests.mappings {
            let url = try #require(ClaudeTokenFileReader.locate(
                label: mapping.label,
                home: fixture.root))
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try Data(ClaudeTokenFileReaderTests.sentinel.utf8).write(to: url)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path)
            _ = await ClaudeTokenFileUsageService(
                store: native,
                transport: ClaudeTokenFileUsageTests.transport(calls: calls))
                .refresh(
                    accountKey: mapping.accountKey.rawValue,
                    fileURL: url,
                    now: now)
        }
        let collector = ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": fixture.root.path],
            store: native,
            reader: ClaudeNativeUsageServiceTests.reader,
            now: { now })
        let rows = collector.cachedAccounts()
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.snapshot != nil })
        #expect(rows.first { $0.displayLabel == "Claude (Gmail)" }?.snapshot?.primary?.usedPercent == 25)
        #expect(rows.first { $0.displayLabel == "Claude (CodeWalnut)" }?.snapshot?.primary?.usedPercent == 5)
        #expect(rows.first { !$0.isActive }?.error == "Usage from saved token")
        let store = Self.appStore(home: fixture.root)
        store.errors[.claude] = forbidden
        store.claudeSwapAccountSnapshots = rows
        let overview = store.menuCardModel(
            for: .claude,
            now: now)
        #expect(overview.subtitleStyle != .error)
        #expect(!overview.subtitleText.contains(forbidden))
        for row in rows {
            let context = ClaudeSwapAccountMenuDisplay.cardContext(
                for: row,
                planLabel: nil,
                adapterError: forbidden,
                switchError: forbidden)
            let model = store.menuCardModel(
                for: .claude,
                context: context,
                now: now)
            #expect(model.subtitleStyle != .error)
            #expect(model.email == row.displayLabel)
            #expect(context.account?.error == nil)
            let card = CLICardsRenderer.makeClaudeSwapCard(
                account: row,
                renderOptions: .init(
                    status: nil,
                    useColor: true,
                    resetStyle: .countdown,
                    weeklyWorkDays: 5,
                    now: now))
            #expect(card.accountProblem == nil)
            let visible = [row.error, model.subtitleText, card.accountProblem, card.sourceLabel]
                .compactMap(\.self).joined(separator: " ")
            for text in [
                "Re-login required",
                "Re-authenticate",
                "cswap",
                "claude-swap",
                "CodexBar",
                ClaudeTokenFileReaderTests.sentinel,
            ] {
                #expect(!visible.contains(text))
            }
        }
        let observations = rows.compactMap { AccountObservationMapper.map($0) }
        #expect(observations.allSatisfy { $0.error == nil })
        Self.verifyOtherSurfaces(rows: rows, forbidden: forbidden, now: now)
        #expect(observations.allSatisfy { $0.credentialState == .ok && $0.measuredAt == now && $0.windows.count == 2 })
        let inventory = AccountInventoryBuilder.build(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            observations: observations)
        let policy = AccountPolicyEngine(policy: .default).evaluate(.init(
            accounts: inventory,
            now: now))
        #expect(policy.accounts.first { $0.accountKey?.rawValue == "claude-1" }?.allowedNow == false)
        #expect(policy.accounts.first { $0.accountKey?.rawValue == "claude-1" }?.reason == .notSignedInHere)
        #expect(policy.accounts.first { $0.accountKey?.rawValue == "claude-2" }?.allowedNow == true)
        #expect(CodexBarCLI.nativeAccountStatusText(
            state: .notSignedInHere,
            measuredAt: now,
            retryAt: nil,
            now: now).contains("Usage from saved token"))
        #expect(calls.read() == 2)
        try ClaudeTokenFileUsageTests.assertNoPersistedSecret(root: stateRoot)
    }

    private static func verifyOtherSurfaces(
        rows: [ProviderAccountUsageSnapshot],
        forbidden: String,
        now: Date)
    {
        let compactAccounts = (0..<4).map { index in
            ProviderAccountUsageSnapshot(
                id: .init(source: "claude-code", opaqueID: "fixture-\(index)"),
                provider: .claude,
                displayLabel: "Claude (Fixture \(index))",
                isActive: false,
                snapshot: rows.first?.snapshot,
                error: "Usage from saved token",
                sourceLabel: "Saved token",
                localLoginState: .notSignedInHere,
                hasUsableCredential: true)
        }
        let compactPlan = AccountMenuLayoutPlanner.plan(accounts: compactAccounts, healthyTailExpanded: true)
        #expect(compactPlan.rows.allSatisfy {
            if case let .compact(row) = $0 { return !row.hasError && row.headroomPercent != nil }
            return false
        })
        let payload = ProviderPayload(
            provider: .claude,
            account: nil,
            version: nil,
            source: "Claude Code",
            status: nil,
            usage: rows.first?.snapshot,
            credits: nil,
            antigravityPlanInfo: nil,
            openaiDashboard: nil,
            error: nil,
            now: rows.first?.snapshot?.updatedAt ?? Date(timeIntervalSince1970: 0))
        let dashboard = DashboardSnapshotBuilder.makeSnapshot(
            usagePayloads: [payload],
            costPayloads: [],
            config: .init(providers: [.init(id: .claude, enabled: true)]),
            identityMode: .full,
            generatedAt: now,
            refreshInterval: 60,
            codexBarVersion: nil,
            accountCollections: [.claude: .init(accounts: rows, adapterError: forbidden, weeklyWorkDays: nil)])
        #expect(dashboard.providers.first?.accounts?.count == 2)
        #expect(dashboard.providers.first?.accounts?.allSatisfy { $0.error == nil && $0.windows.count == 2 } == true)
        #expect(dashboard.providers.first?.accountsError == nil)
    }

    @MainActor static func appStore(home: URL) -> UsageStore {
        let settings = testSettingsStore(
            suiteName: "ClaudeTokenFileProjectionTests",
            userDefaults: InMemoryUserDefaults())
        settings.statusChecksEnabled = false
        settings.costUsageEnabled = false
        let store = UsageStore(
            fetcher: .init(environment: ["HOME": home.path]),
            browserDetection: .init(homeDirectory: home.path),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: ["HOME": home.path])
        store._test_widgetSnapshotSaveOverride = { _ in }
        return store
    }
}

extension ClaudeTokenFileProjectionTests {
    @Test func `account config roundtrips explicit token path and probe model without storing a token`() throws {
        let data = Data(#"""
        {"accounts":[{"accountKey":"claude-2","provider":"claude","label":"Claude (Gmail)",
        "source":{"kind":"claude-swap","id":"2"},"tokenFile":"~/private/fixture.token",
        "tokenProbeModel":"fixture-model"}]}
        """#.utf8)
        let config = try AgentBarConfigLoader.decode(data).config
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
        let accounts = try #require(object["accounts"] as? [[String: Any]])
        #expect(accounts.first?["tokenFile"] as? String == "~/private/fixture.token")
        #expect(accounts.first?["tokenProbeModel"] as? String == "fixture-model")
    }
}

extension ClaudeTokenFileProjectionTests {
    @Test(arguments: [false, true])
    func `refresh uses fresh live usage first and otherwise probes each configured saved token`(
        _ nativeFresh: Bool) async throws
    {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let now = ClaudeTokenFileUsageTests.now
        let calls = ClaudeNativeFixtureBox(0)
        var mappings = ClaudeNativeAccountBindingTests.mappings
        mappings[0].email = "fixture@codewalnut.com"
        mappings[1].email = "fixture@gmail.com"
        for mapping in mappings {
            let url = try #require(ClaudeTokenFileReader.locate(
                label: mapping.label,
                home: fixture.root))
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try Data(ClaudeTokenFileReaderTests.sentinel.utf8).write(to: url)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path)
        }
        let native = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        let collector = ClaudeNativeAccountCollector(
            mappings: mappings,
            environment: ["HOME": fixture.root.path],
            store: native,
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: { .init(
                identity: .init(email: "fixture@gmail.com"),
                state: .signedIn,
                usage: nativeFresh ? ClaudeNativePresentationTests.usage(
                    email: "fixture@gmail.com",
                    now: now) : nil,
                attested: nativeFresh,
                issue: nativeFresh ? nil : .denied) },
            tokenTransport: ClaudeTokenFileUsageTests.transport(calls: calls),
            now: { now })
        let rows = await collector.refresh()
        #expect(calls.read() == (nativeFresh ? 1 : 2))
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.snapshot != nil && !$0.usesLastKnownUsage })
        #expect(rows.first { $0.isActive }?.localLoginState == .signedIn)
        #expect(rows.first { $0.isActive }?.error == (nativeFresh ? nil : "Signed in on this Mac"))
        let cached = collector.cachedAccounts()
        #expect(cached.allSatisfy { $0.snapshot?.updatedAt == now })
        #expect(calls.read() == (nativeFresh ? 1 : 2))
    }
}

extension ClaudeTokenFileProjectionTests {
    @Test func `CLI list recommend and chain read stale saved quotas without paid probes`() async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let now = ClaudeTokenFileUsageTests.now
        let calls = ClaudeNativeFixtureBox(0)
        let paths = AgentBarStatePaths(root: fixture.root.appendingPathComponent("state"))
        let store = ClaudeNativeUsageStore(root: paths.root)
        let transport = ClaudeTokenFileUsageTests.transport(calls: calls)
        var mapping = ClaudeNativeAccountBindingTests.mappings[1]
        mapping.email = "fixture@gmail.com"
        mapping.tokenFile = fixture.token.path
        var config = CodexBarConfig(providers: [.init(
            id: .claude,
            enabled: true)])
        try config.setOpaqueSection(
            "accounts",
            data: JSONEncoder().encode([mapping]))
        _ = await ClaudeTokenFileUsageService(
            store: store,
            transport: transport).refresh(
            accountKey: "claude-2",
            fileURL: fixture.token,
            now: now)
        for verb in ["list", "recommend", "chain", "status"] {
            let request = try AccountsCommandRequest(
                path: ["accounts", verb],
                values: .init(positional: [], options: [:], flags: []))
            let source = CLIAgentBarUsageSource(
                config: config,
                paths: paths,
                homes: .init(
                    baseEnvironment: ["HOME": fixture.root.path],
                    userHome: fixture.root),
                configURL: fixture.root.appendingPathComponent("config.json"),
                cached: false,
                probeClaudeTokens: request.permitsClaudeTokenProbe,
                claudeTokenTransport: transport,
                claudeReader: ClaudeNativeUsageServiceTests.reader,
                nativeClaudeRefresh: { .init(
                    identity: .init(email: "fixture@gmail.com"),
                    state: .signedIn,
                    issue: .denied) },
                now: { now.addingTimeInterval(7200) })
            let rows = try await source.observations()
            #expect(rows.count == 1)
            #expect(rows.first?.windows.first?.usedPercent == 5)
            #expect(rows.first?.credentialState == .ok)
            #expect(rows.first?.measuredAt == (verb == "status" ? now.addingTimeInterval(7200) : now))
            #expect(calls.read() == (verb == "status" ? 2 : 1))
        }
    }

    @Test @MainActor func `retained native windows cannot display the retired adapter as a plan`() throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let now = ClaudeTokenFileUsageTests.now
        let native = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        try native.bind(
            accountKey: "claude-2",
            binding: .init(
                email: "fixture@gmail.com",
                source: "claude-swap:2"))
        let old = ProviderAccountUsageSnapshot(
            id: .init(
                source: "claude-swap",
                opaqueID: "2"),
            provider: .claude,
            displayLabel: "Claude (Gmail)",
            accountEmail: "fixture@gmail.com",
            isActive: true,
            snapshot: ClaudeNativePresentationTests.usage(
                email: "fixture@gmail.com",
                now: now),
            error: "Re-login required",
            sourceLabel: "claude-swap")
        ClaudeSwapRetainedUsageStore.save(
            [old],
            fileURL: native.fileURL.deletingLastPathComponent()
                .appendingPathComponent("claude-swap-retained-usage.json"))
        let collector = ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": fixture.root.path],
            store: native,
            reader: ClaudeNativeUsageServiceTests.reader,
            now: { now })
        let candidate = collector.cachedAccounts().first { $0.isActive }
        let row = try #require(candidate)
        #expect(row.snapshot?.primary?.usedPercent == 25)
        #expect(row.snapshot?.identity?.loginMethod == nil)
        let model = Self.appStore(home: fixture.root).menuCardModel(
            for: .claude,
            context:
            ClaudeSwapAccountMenuDisplay.cardContext(
                for: row,
                planLabel: nil,
                adapterError: nil,
                switchError: nil),
            now: now)
        #expect(model.planText == nil)
        #expect(model.subtitleStyle != .error)
    }
}

extension ClaudeTokenFileProjectionTests {
    @Test func `verified account cooldown also gates saved token fallback after live access expires`() async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let now = ClaudeTokenFileUsageTests.now
        let clock = ClaudeNativeFixtureBox(now)
        let calls = ClaudeNativeFixtureBox(0)
        let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        var mapping = ClaudeNativeAccountBindingTests.mappings[1]
        mapping.email = "fixture@gmail.com"
        mapping.tokenFile = fixture.token.path
        try ClaudeUsageBackoffStore(root: store.fileURL.deletingLastPathComponent()).record(
            accountID: "email:fixture@gmail.com",
            retryAt: now.addingTimeInterval(900),
            now: now)
        let collector = ClaudeNativeAccountCollector(
            mappings: [mapping],
            environment: ["HOME": fixture.root.path],
            store: store,
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: { .init(
                identity: .init(email: "fixture@gmail.com"),
                state: .signedInAwaitingRefresh) },
            tokenTransport: ClaudeTokenFileUsageTests.transport(calls: calls),
            now: { clock.read() })
        let blocked = await collector.refresh(manual: true)
        #expect(calls.read() == 0)
        #expect(blocked.first?.usageRetryAt == now.addingTimeInterval(900))
        clock.update { $0 = now.addingTimeInterval(901) }
        let measured = await collector.refresh()
        #expect(calls.read() == 1)
        #expect(measured.first?.snapshot?.primary?.usedPercent == 5)
        #expect(measured.first?.localLoginState == .signedIn)
    }
}

extension ClaudeTokenFileProjectionTests {
    @Test(arguments: [2.0, 94.0])
    func `weekly only saved usage projects one window and respects role floors`(_ used: Double) async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let now = ClaudeTokenFileUsageTests.now
        let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        var headers = ClaudeTokenFileUsageTests.headers.filter { !$0.key.contains("-5h-") }
        headers["anthropic-ratelimit-unified-status"] = "allowed"
        headers["anthropic-ratelimit-unified-7d-status"] = "allowed"
        headers["anthropic-ratelimit-unified-representative-claim"] = "seven_day"
        headers["anthropic-ratelimit-unified-7d-utilization"] = String(used / 100)
        _ = await ClaudeTokenFileUsageService(
            store: store,
            transport: ClaudeTokenFileUsageTests.transport(
                calls: ClaudeNativeFixtureBox(0), headers: headers)).refresh(
            accountKey: "claude-2", fileURL: fixture.token, now: now)
        var mapping = ClaudeNativeAccountBindingTests.mappings[1]
        mapping.email = "fixture@gmail.com"
        mapping.tokenFile = fixture.token.path
        let collector = ClaudeNativeAccountCollector(
            mappings: [mapping],
            environment: ["HOME": fixture.root.path],
            store: store,
            reader: ClaudeNativeUsageServiceTests.reader,
            now: { now })
        let rows = collector.cachedAccounts()
        let observation = try #require(rows.first.flatMap { AccountObservationMapper.map($0) })
        #expect(observation.localLoginState == .signedIn)
        #expect(observation.windows.count == 1)
        #expect(observation.windows.first?.kind == .weekly)
        let inventory = AccountInventoryBuilder.build(mappings: [mapping], observations: [observation])
        let unknown = AccountInventoryBuilder.build(
            mappings: [mapping],
            observations: [.init(
                ref: observation.ref, credentialState: .ok, measuredAt: now, localLoginState: .signedIn)])
        var policy = AccountPolicy.default
        policy.providers[.claude]?.floor = .percent(15)
        if used < 85 {
            let recommendation = AccountPolicyEngine(policy: policy).recommend(.init(
                role: .reviewer, accounts: inventory, now: now))
            #expect(recommendation.target?.accountKey == mapping.accountKey)
        }
        // Rule: signed-in, healthy, non-exhausted accounts may use unknown/stale quota; fresh known floors block.
        for role in [AgentRole.planner, .reviewer, .verify] {
            let unknownEvaluation = AccountPolicyEngine(policy: policy).evaluate(.init(
                role: role, accounts: unknown, now: now))
            #expect(unknownEvaluation.accounts.first?.allowedNow == true)
            #expect(unknownEvaluation.accounts.first?.warnings.contains(.usageUnknown) == true)
            for age in [0.0, 7200.0] {
                let evaluation = AccountPolicyEngine(policy: policy).evaluate(.init(
                    role: role, accounts: inventory, now: now.addingTimeInterval(age)))
                #expect(evaluation.accounts.first?.allowedNow == (age > 0 || used < 85))
                if age > 0 {
                    #expect(evaluation.accounts.first?.remainingPercentBinding == nil)
                    #expect(evaluation.accounts.first?.warnings.contains(.usageUnknown) == true)
                } else if used >= 85 {
                    #expect(evaluation.accounts.first?.atOrBelowFloor == true)
                }
            }
        }
    }
}

import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct ClaudeUsageBackoffPresentationTests {
    @Test
    func `retry text respects twelve hour locale and includes dates outside today`() throws {
        let deadline = try #require(ISO8601DateParser.parse("2026-10-26T12:34:00Z"))
        let timeZone = try #require(TimeZone(secondsFromGMT: 7200))
        let locale = Locale(identifier: "en_US")
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.timeStyle = .short
        #expect(ClaudeUsageBackoffPresentation.message(
            retryAt: deadline,
            hasUsage: true,
            now: deadline.addingTimeInterval(-1),
            timeZone: timeZone,
            locale: locale) == L("Stale · retrying at %@", formatter.string(from: deadline)))
        formatter.dateStyle = .short
        #expect(ClaudeUsageBackoffPresentation.message(
            retryAt: deadline,
            hasUsage: true,
            now: deadline.addingTimeInterval(-86400),
            timeZone: timeZone,
            locale: locale) == L("Stale · retrying at %@", formatter.string(from: deadline)))
    }

    @Test
    func `fleet retry cards retain visible device and measurement provenance`() {
        let store = self.makeStore()
        let now = Date(timeIntervalSince1970: 1_793_000_000)
        let payload = AccountSnapshotSyncPayload(
            provider: .claude,
            deviceID: "fixture-peer",
            accountKey: "fixture-account",
            fetchedAt: now.addingTimeInterval(-300),
            displayLabel: "Fixture",
            usage: AgentBarAccountMenuTests().usage(percent: 25),
            usageRetryAt: now.addingTimeInterval(2975))
        let context = FleetAccountMenuPlanner.cardContext(snapshot: payload, deviceName: "Peer", now: now)
        let model = store.menuCardModel(for: .claude, context: context, now: now)
        let visibleText = [model.subtitleText, model.lastKnownUsageText].compactMap(\.self).joined(separator: " · ")
        #expect(visibleText.contains(FleetAccountMenuPlanner.badge(
            deviceName: "Peer", fetchedAt: payload.fetchedAt, now: now)))
        #expect(model.subtitleStyle == .info)
        #expect(!model.metrics.isEmpty)
    }

    @Test(arguments: [false, true])
    func `live ambient Claude retry card is informational with and without retained usage`(hasUsage: Bool) {
        let store = self.makeStore()
        let now = Date(timeIntervalSince1970: 1_793_000_000)
        let retryAt = now.addingTimeInterval(2975)
        if hasUsage { store.snapshots[.claude] = AgentBarAccountMenuTests().usage(percent: 25) }
        store.claudeUsageRetryAt = retryAt
        store.errors[.claude] = "fixture rate limit"
        let model = store.menuCardModel(for: .claude, now: now)
        #expect(model.subtitleText == ClaudeUsageBackoffPresentation.message(
            retryAt: retryAt, hasUsage: hasUsage, now: now))
        #expect(model.subtitleStyle == .info)
        #expect(model.metrics.isEmpty == !hasUsage)
    }

    @Test
    func `saved absurd peer deadlines do not keep usage cards in a retry state`() throws {
        let store = self.makeStore()
        let now = Date(timeIntervalSince1970: 1_793_000_000)
        let payload = AccountSnapshotSyncPayload(
            provider: .claude,
            deviceID: "fixture-peer",
            accountKey: "fixture-account",
            fetchedAt: now,
            displayLabel: "Fixture",
            usage: AgentBarAccountMenuTests().usage(percent: 25),
            usageRetryAt: now.addingTimeInterval(99_999_999_999))
        let saved = try JSONDecoder().decode(AccountSnapshotSyncPayload.self, from: JSONEncoder().encode(payload))
        let context = FleetAccountMenuPlanner.cardContext(snapshot: saved, deviceName: "Peer", now: now)
        let model = store.menuCardModel(for: .claude, context: context, now: now)
        #expect(context.account?.usageRetryAt == nil)
        #expect(model.subtitleText == FleetAccountMenuPlanner.badge(
            deviceName: "Peer", fetchedAt: now, now: now))
        #expect(model.subtitleStyle == .info)
        #expect(!model.metrics.isEmpty)
    }

    private func makeStore() -> UsageStore {
        UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: testSettingsStore(
                suiteName: "BackoffPresentationRegression", userDefaults: InMemoryUserDefaults()),
            startupBehavior: .testing,
            environmentBase: [:])
    }

    @Test
    func `fleet card context keeps the remote retry deadline and shows the same neutral text`() {
        let settings = testSettingsStore(
            suiteName: "FleetBackoffPresentation", userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let now = Date(timeIntervalSince1970: 1_793_000_000)
        let retryAt = now.addingTimeInterval(2975)
        let payload = AccountSnapshotSyncPayload(
            provider: .claude,
            deviceID: "fixture-peer",
            accountIdentity: "fixture@example.invalid",
            displayLabel: "Fixture",
            usage: AgentBarAccountMenuTests().usage(percent: 25),
            usageRetryAt: retryAt)
        let context = FleetAccountMenuPlanner.cardContext(snapshot: payload, deviceName: "Peer", now: now)
        let model = store.menuCardModel(for: .claude, context: context, now: now)
        #expect(model.subtitleText == ClaudeUsageBackoffPresentation.message(
            retryAt: retryAt, hasUsage: true, now: now))
        #expect(model.subtitleStyle == .info)
        #expect(!model.metrics.isEmpty)
    }

    @Test
    func `retry text uses the supplied local timezone and ends when the deadline expires`() throws {
        let deadline = try #require(ISO8601DateParser.parse("2026-10-26T12:34:00Z"))
        let timezone = try #require(TimeZone(secondsFromGMT: 7200))
        // Match the app: the system short time style in the supplied zone, not a fixed 24-hour clock.
        let formatter = DateFormatter()
        formatter.timeZone = timezone
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        let expectedTime = formatter.string(from: deadline)
        #expect(ClaudeUsageBackoffPresentation.message(
            retryAt: deadline, hasUsage: true, now: deadline.addingTimeInterval(-1), timeZone: timezone) ==
            L("Stale · retrying at %@", expectedTime))
        #expect(ClaudeUsageBackoffPresentation.message(
            retryAt: deadline, hasUsage: false, now: deadline.addingTimeInterval(-1), timeZone: timezone) ==
            L("Rate limited · retrying at %@", expectedTime))
        #expect(ClaudeUsageBackoffPresentation.message(
            retryAt: deadline, hasUsage: true, now: deadline, timeZone: timezone) == nil)
    }

    @Test(arguments: [nil, "fixture@example.invalid"] as [String?])
    func `blocked adapter retains usage without claiming an unverified live login`(email: String?) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = AgentBarAccountMenuTests().makeSettings(root: root)
        defer { settings.configFileWatcher?.stop(); try? FileManager.default.removeItem(at: root) }
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let now = Date(timeIntervalSince1970: 1_793_000_000)
        let deadline = now.addingTimeInterval(2975)
        store.claudeSwapAccountSnapshots = [.init(
            id: .init(source: "claude-swap", opaqueID: "1"),
            provider: .claude,
            displayLabel: "",
            accountEmail: email,
            isActive: true,
            snapshot: AgentBarAccountMenuTests().usage(percent: 25),
            error: "Usage unavailable.",
            sourceLabel: "claude-swap")]
        store.claudeSwapLastError = "Previous error"
        store.retainClaudeSwapUsageDuringBackoff(retryAt: deadline, now: now)
        let retained = try #require(store.claudeSwapAccountSnapshots.first)
        #expect(retained.snapshot?.primary?.usedPercent == 25)
        #expect(retained.usesLastKnownUsage)
        #expect(!retained.isActive)
        #expect(retained.usageRetryAt == deadline)
        #expect(retained.error == nil)
        #expect(!retained.displayLabel.isEmpty)
        #expect(store.claudeSwapLastError == nil)
    }
}

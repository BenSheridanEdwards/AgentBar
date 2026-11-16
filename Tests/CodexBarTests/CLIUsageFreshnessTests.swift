import AgentBarBridge
import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIUsageFreshnessTests {
    private let now = Date(timeIntervalSince1970: 1_795_000_000)

    @Test(arguments: [0, 1, 2])
    func `weekly only Claude never labels a week as a session`(shape: Int) throws {
        let weekly = RateWindow(usedPercent: 100, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)
        let usage = UsageSnapshot(
            primary: shape == 0 ? nil : weekly,
            secondary: shape == 2 ? nil : weekly,
            updatedAt: self.now)
        let text = self.text(usage)
        #expect(text.contains("Session: not reported"))
        #expect(!text.contains("Session: 0%"))
        let payload = self.payload(usage)
        #expect(payload.rateWindowLabels?.primary != "Session")
        let metrics = CLIRenderer.collectCardMetrics(
            provider: .claude, snapshot: usage, resetStyle: .countdown, now: self.now)
        #expect(metrics.count == 1)
        let mapped = try #require(AccountObservationMapper.map(
            provider: .claude, identity: .init(source: "claude-swap", opaqueID: "1"), snapshot: usage))
        #expect(mapped.windows.map(\.kind) == [.weekly])
    }

    @Test func `old exact reading is explicitly stale with a dated timestamp and passed reset`() throws {
        let measuredAt = self.now.addingTimeInterval(-14 * 86400)
        let usage = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 100,
                windowMinutes: 300,
                resetsAt: measuredAt.addingTimeInterval(3600),
                resetDescription: nil),
            secondary: nil,
            updatedAt: measuredAt,
            dataConfidence: .exact)
        let text = self.text(usage)
        #expect(text.contains("stale"))
        #expect(text.contains("2026-"))
        #expect(text.contains("Reset time passed"))
        #expect(!text.contains("Resets now"))
        let payload = self.payload(usage)
        #expect(payload.usage?.dataConfidence != .exact)
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        #expect(json["usageFreshness"] as? String == "stale")
        #expect(payload.usage?.updatedAt == measuredAt)
    }

    @Test func `freshness boundary uses the policy default and an injected clock`() {
        let usage = UsageSnapshot(
            primary: nil,
            secondary: nil,
            updatedAt: self.now.addingTimeInterval(-600),
            dataConfidence: .exact)
        #expect(self.payload(usage).usage?.dataConfidence == .exact)
        let status = CodexBarCLI.nativeAccountStatusText(
            state: .signedIn, measuredAt: usage.updatedAt, retryAt: nil, now: self.now)
        #expect(status.contains("as of 2026-"))
        #expect(!status.contains("as of Updated"))
    }

    @Test(arguments: [0.0, 601.0])
    func `non Claude usage uses the injected clock for text and JSON freshness`(age: TimeInterval) throws {
        let measuredAt = Date(timeIntervalSince1970: 1)
        let usage = UsageSnapshot(
            primary: RateWindow(usedPercent: 25, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: measuredAt,
            dataConfidence: .exact)
        let now = measuredAt.addingTimeInterval(age)
        let text = CodexBarCLI.usageAccountOutput(
            provider: .mistral, mappings: [], usage: usage, status: nil, format: .text, clock: { now })
        let json = CodexBarCLI.usageAccountOutput(
            provider: .mistral, mappings: [], usage: usage, status: nil, format: .json, clock: { now })
        let output = text.sections.joined(separator: "\n")
        #expect(output.contains("Usage stale · as of 1970-01-01T00:00:01Z") == (age > 600))
        let payload = try #require(json.payload.first)
        #expect(payload.usageFreshness?.rawValue == (age > 600 ? "stale" : "fresh"))
        #expect(payload.usage?.dataConfidence == (age > 600 ? .unknown : .exact))
        #expect(payload.usage?.updatedAt == measuredAt)
    }

    @Test(arguments: [false, true])
    func `Claude without quota windows does not report a missing session`(spendOnly: Bool) {
        let usage = UsageSnapshot(primary: nil, secondary: nil, updatedAt: self.now)
            .with(providerCost: spendOnly ? ProviderCostSnapshot(
                used: 12, limit: 100, currencyCode: "USD", updatedAt: self.now) : nil)
        #expect(!self.text(usage).contains("Session: not reported"))
        let info = CLIRenderer.collectCardInfoLines(
            provider: .claude, snapshot: usage, credits: nil, notes: [], useColor: false, now: self.now)
        #expect(!info.contains { $0.contains("Session: not reported") })
    }

    @Test(arguments: [false, true])
    func `missing session information never replaces a brief Claude status`(useColor: Bool) {
        let weekly = UsageSnapshot(
            primary: nil,
            secondary: RateWindow(usedPercent: 30, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            updatedAt: self.now)
        let info = CLIRenderer.collectCardInfoLines(
            provider: .claude, snapshot: weekly, credits: nil, notes: [], useColor: useColor, now: self.now)
        let card = CLICardModel(
            provider: .claude,
            title: "Claude",
            sourceLabel: "fixture",
            planBadge: nil,
            accountLine: nil,
            infoLines: info + ["Usage unavailable"],
            metrics: [],
            extraLines: [],
            statusLine: nil)
        #expect(CLICardsBriefRenderer.makeRows(cards: [card]).first?.accountProblem == "Usage unavailable")
    }

    private func text(_ usage: UsageSnapshot) -> String {
        CLIRenderer.renderText(
            provider: .claude,
            snapshot: usage,
            credits: nil,
            context: .init(header: "Claude", status: nil, useColor: false, resetStyle: .countdown),
            now: self.now)
    }

    private func payload(_ usage: UsageSnapshot) -> ProviderPayload {
        ProviderPayload(
            provider: .claude,
            account: nil,
            version: nil,
            source: "fixture",
            status: nil,
            usage: usage,
            credits: nil,
            antigravityPlanInfo: nil,
            openaiDashboard: nil,
            error: nil,
            now: self.now)
    }
}

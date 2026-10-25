import Foundation
import Testing
@testable import AgentBarKit

struct AccountExpiryTests {
    @Test
    func `leap day and timezone offsets produce the expected instant`() throws {
        let leap = try AccountExpiry(parsing: "2024-02-29T23:30:00.5-05:00")
        #expect(leap.wireText == "2024-03-01T04:30:00.5Z")
        #expect(leap.instant == Self.instant(2024, 3, 1, (4, 30, 0), fraction: 0.5))
        let century = try AccountExpiry(parsing: "2000-02-29T00:00:00Z")
        #expect(century.instant == Self.instant(2000, 2, 29))
        let shifted = try AccountExpiry(parsing: "2026-01-01T00:30:00+05:45")
        #expect(shifted.wireText == "2025-12-31T18:45:00Z")
        #expect(shifted.instant == Self.instant(2025, 12, 31, (18, 45, 0)))
        let zero = try AccountExpiry(parsing: "2026-10-23T14:01:55+00:00")
        #expect(zero.wireText == "2026-10-23T14:01:55Z")
        #expect(zero.instant == Self.instant(2026, 10, 23, (14, 1, 55)))
    }

    @Test
    func `date only expiry becomes the following midnight UTC`() throws {
        let leap = try AccountExpiry(parsing: "2024-02-29")
        #expect(leap.configText == "2024-02-29")
        #expect(leap.wireText == "2024-03-01T00:00:00Z")
        #expect(leap.instant == Self.instant(2024, 3, 1))
        let year = try AccountExpiry(parsing: "2026-12-31")
        #expect(year.configText == "2026-12-31")
        #expect(year.wireText == "2027-01-01T00:00:00Z")
        #expect(year.instant == Self.instant(2027, 1, 1))
        let encoded = try #require(String(bytes: AgentBarJSON.encoder().encode(leap), encoding: .utf8))
        #expect(encoded == "\"2024-03-01T00:00:00Z\"")
    }

    @Test(arguments: [
        "2026-02-30",
        "2023-02-29",
        "1900-02-29",
        "2026-13-01",
        "2026-00-10",
        "2026-10-00",
        "2026-10-23T14:01:55",
        "2026-10-23T14:01Z",
        "2026-10-23T14:01:55z",
        "2026-10-23t14:01:55Z",
        "2026-10-23 14:01:55Z",
        "2026-10-23T14:01:55+0000",
        "2026-10-23T24:00:00Z",
        "2026-10-23T14:01:60Z",
        "2026-10-23T14:01:55.1234Z",
        "2026-10-23T14:01:55.Z",
        "P1D",
        "tomorrow",
        "",
    ])
    func `invalid dates timezone less timestamps and excess precision fail`(_ raw: String) {
        #expect(throws: AccountExpiryError.self) { try AccountExpiry(parsing: raw) }
    }

    @Test
    func `fractional timestamps retain precision through config and DTO encoding`() throws {
        let expiry = try AccountExpiry(parsing: "2026-10-23T19:01:55.12+05:00")
        #expect(expiry.configText == "2026-10-23T14:01:55.12Z")
        #expect(expiry.wireText == "2026-10-23T14:01:55.12Z")
        #expect(expiry.instant == Self.instant(2026, 10, 23, (14, 1, 55), fraction: 0.12))
        let dto = try #require(String(bytes: AgentBarJSON.encoder().encode(expiry), encoding: .utf8))
        #expect(dto == "\"2026-10-23T14:01:55.12Z\"")

        let trailing = try AccountExpiry(parsing: "2026-10-23T14:01:55.120Z")
        #expect(trailing.wireText == "2026-10-23T14:01:55.120Z")
        #expect(trailing.configText == "2026-10-23T14:01:55.120Z")
        let single = try AccountExpiry(parsing: "2026-10-23T14:01:55.5Z")
        #expect(single.wireText == "2026-10-23T14:01:55.5Z")

        let accounts = Data(
            #"[{"accountKey":"codex-1","provider":"codex","label":"One","source":{"kind":"codex-managed","id":"one"}}]"#
                .utf8)
        let edited = try AccountConfigEditor.annotations(
            in: accounts,
            key: key("codex-1"),
            patch: AccountAnnotationPatch(expiresAt: .set(expiry)),
            applied: true)
        let saved = try #require(String(bytes: edited.accountsJSON, encoding: .utf8))
        #expect(saved.contains(#""expiresAt":"2026-10-23T14:01:55.12Z""#))
        let change = try #require(String(bytes: AgentBarJSON.encoder().encode(edited.change), encoding: .utf8))
        #expect(change.contains("2026-10-23T14:01:55.12Z"))
        #expect(!change.contains("+05:00"))

        let dateOnly = try AccountExpiry(parsing: "2024-02-29")
        let dated = try AccountConfigEditor.annotations(
            in: accounts,
            key: key("codex-1"),
            patch: AccountAnnotationPatch(expiresAt: .set(dateOnly)),
            applied: false)
        let datedText = try #require(String(bytes: dated.accountsJSON, encoding: .utf8))
        #expect(datedText.contains(#""expiresAt":"2024-02-29""#))
        #expect(!datedText.contains("2024-03-01T00:00:00Z"))
        let datedChange = try #require(String(bytes: AgentBarJSON.encoder().encode(dated.change), encoding: .utf8))
        #expect(datedChange.contains("2024-03-01T00:00:00Z"))
    }

    @Test
    func `expiry instants ignore the local timezone and daylight saving transitions`() throws {
        let spring = try AccountExpiry(parsing: "2026-03-08")
        #expect(spring.wireText == "2026-03-09T00:00:00Z")
        #expect(spring.instant == Self.instant(2026, 3, 9))
        let autumn = try AccountExpiry(parsing: "2026-11-01T01:30:00-04:00")
        #expect(autumn.wireText == "2026-11-01T05:30:00Z")
        #expect(autumn.instant == Self.instant(2026, 11, 1, (5, 30, 0)))
        let gap = try AccountExpiry(parsing: "2026-03-08T02:30:00.25-05:00")
        #expect(gap.wireText == "2026-03-08T07:30:00.25Z")
        #expect(gap.instant == Self.instant(2026, 3, 8, (7, 30, 0), fraction: 0.25))
        let epoch = try AccountExpiry(parsing: "1970-01-01T00:00:00Z")
        #expect(epoch.instant.timeIntervalSince1970 == 0)
    }

    @Test
    func `expiry input is bounded at 64 bytes and errors omit the value`() throws {
        let prefix = "2024-02-29"
        let bounded = prefix + String(repeating: "x", count: 64 - prefix.utf8.count)
        #expect(bounded.utf8.count == 64)
        let longer = bounded + "y"
        #expect(longer.utf8.count == 65)
        for raw in [bounded, longer, "2024-02-29\u{0000}zqx-expiry-secret"] {
            do {
                _ = try AccountExpiry(parsing: raw)
                Issue.record("Expected expiry to reject a bounded or invalid value")
            } catch let error as AccountExpiryError {
                let rendered = String(describing: error) + error.localizedDescription
                #expect(!rendered.contains("zqx-expiry-secret"))
                #expect(!rendered.contains("2024-02-29"))
                #expect(!rendered.contains(raw))
            }
        }
        let loaded = try AgentBarConfigLoader.decode(Data("""
        {"machine":{"id":"mini"},"accounts":[{"accountKey":"codex-1","provider":"codex","label":"Codex",\
        "source":{"kind":"codex-managed","id":"one"},"expiresAt":"\(longer)zqx-expiry-secret"}]}
        """.utf8))
        #expect(loaded.config.accounts.first?.status == .disabled)
        #expect(loaded.config.accounts.first?.expiresAt == nil)
        let issues = try #require(String(bytes: AgentBarJSON.encoder().encode(loaded.issues), encoding: .utf8))
        #expect(!issues.contains("zqx-expiry-secret"))
        #expect(!issues.contains(longer))
    }

    private static func instant(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ time: (hour: Int, minute: Int, second: Int) = (0, 0, 0),
        fraction: Double = 0) -> Date
    {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = calendar.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: time.hour,
            minute: time.minute,
            second: time.second))!
        return date.addingTimeInterval(fraction)
    }
}

import Foundation
import Testing
@testable import CodexBar

struct SpendDashboardDayCountTests {
    @Test
    func `covered day count stays exact across a Europe London DST change`() throws {
        var london = Calendar(identifier: .gregorian)
        london.timeZone = try #require(TimeZone(identifier: "Europe/London"))
        let start = try #require(london.date(from: DateComponents(year: 2026, month: 9, day: 28)))
        let end = try #require(london.date(from: DateComponents(year: 2026, month: 10, day: 27, hour: 13)))
        #expect(SpendDashboardModel.dayCount(in: start...end, calendar: london) == 30)
        #expect(SpendDashboardModel.dayCount(in: end...end, calendar: london) == 1)
        #expect(SpendDashboardModel.dayCount(in: nil, calendar: london) == 0)
    }

    @Test
    func `covered day count stays exact when DST starts at midnight`() throws {
        var havana = Calendar(identifier: .gregorian)
        havana.timeZone = try #require(TimeZone(identifier: "America/Havana"))
        let noon = try #require(havana.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        let next = try #require(havana.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 12)))
        #expect(SpendDashboardModel.dayCount(in: havana.startOfDay(for: noon)...next, calendar: havana) == 2)
    }

    @Test
    func `covered day count in UTC spans the London DST weekend unchanged`() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        let start = try #require(utc.date(from: DateComponents(year: 2026, month: 10, day: 20)))
        let end = try #require(utc.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 23)))
        #expect(SpendDashboardModel.dayCount(in: start...end, calendar: utc) == 11)
    }
}

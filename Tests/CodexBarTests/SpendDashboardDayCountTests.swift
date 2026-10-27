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
}

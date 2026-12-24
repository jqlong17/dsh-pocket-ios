import XCTest
@testable import DSHKit

final class SessionTimestampLabelTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return c
    }

    private var timeZone: TimeZone { TimeZone(secondsFromGMT: 8 * 3600)! }

    /// 用固定日历造一个时刻，返回毫秒时间戳。
    private func ms(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Double {
        var comps = DateComponents()
        comps.year = y; comps.month = m; comps.day = d; comps.hour = h; comps.minute = min
        return calendar.date(from: comps)!.timeIntervalSince1970 * 1000
    }

    private func make(_ value: Double, now: Date, locale: String = "zh_CN") -> String {
        SessionTimestampLabel.make(lastActivityMilliseconds: value,
                                   now: now,
                                   calendar: calendar,
                                   locale: Locale(identifier: locale),
                                   timeZone: timeZone,
                                   todayLabel: locale.hasPrefix("zh") ? "今天" : "Today",
                                   yesterdayLabel: locale.hasPrefix("zh") ? "昨天" : "Yesterday")
    }

    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 18, minute: 0))! }

    // 今天：只显示时分，不重复日期
    func testTodayUsesClockOnly() {
        let label = make(ms(2026, 12, 2, 14, 5), now: now)
        XCTAssertTrue(label.hasPrefix("今天 "), label)
        XCTAssertTrue(label.contains("14:05") || label.contains("2:05"), label)
    }

    // 昨天
    func testYesterday() {
        let label = make(ms(2026, 12, 1, 21, 5), now: now)
        XCTAssertTrue(label.hasPrefix("昨天 "), label)
    }

    // 今年更早：月日 + 时分
    func testThisYearIncludesMonthAndDay() {
        let label = make(ms(2026, 3, 4, 9, 30), now: now)
        XCTAssertTrue(label.hasPrefix("3月4日"), label)
        XCTAssertFalse(label.contains("2026年"), "今年不应该再带年份：\(label)")
    }

    // 往年：带年份
    func testOtherYearIncludesYear() {
        let label = make(ms(2025, 11, 5, 8, 0), now: now)
        XCTAssertTrue(label.contains("2025"), label)
    }

    // 英文环境下不出现中文
    func testEnglishLocale() {
        let label = make(ms(2026, 12, 2, 14, 5), now: now, locale: "en_US")
        XCTAssertTrue(label.hasPrefix("Today "), label)
        XCTAssertFalse(label.contains("今天"), label)
    }

    // 非法/缺失时间戳不崩，也不显示 1970
    func testZeroTimestampIsEmpty() {
        XCTAssertEqual(make(0, now: now), "")
        XCTAssertEqual(make(-1, now: now), "")
    }

    // 毫秒/秒混用会差三个数量级：这里钉死单位
    func testMillisecondsUnit() {
        let label = make(ms(2026, 12, 2, 14, 5), now: now)
        XCTAssertFalse(label.contains("1970"), "把毫秒当秒会得到 1970：\(label)")
    }

    // 回归：演示模式曾用 Date().timeIntervalSince1970（秒）构造 updatedAt，导致列表全显示 1970年1月22日
    func testDemoSessionTimestampsAreMillisecondsAndNeverShow1970() {
        let oneMinuteAgo = DemoModePolicy.sessionUpdatedAtMilliseconds(now: now, secondsAgo: 60)
        let oneDayAgo = DemoModePolicy.sessionUpdatedAtMilliseconds(now: now, secondsAgo: 86_400)
        let twoDaysAgo = DemoModePolicy.sessionUpdatedAtMilliseconds(now: now, secondsAgo: 172_800)

        let todayText = make(oneMinuteAgo, now: now)
        let yesterdayText = make(oneDayAgo, now: now)
        let olderText = make(twoDaysAgo, now: now)

        XCTAssertTrue(todayText.hasPrefix("今天 "), "1 分钟前的演示会话应显示今天：\(todayText)")
        XCTAssertTrue(yesterdayText.hasPrefix("昨天 "), "1 天前的演示会话应显示昨天：\(yesterdayText)")
        XCTAssertFalse(olderText.contains("1970"), "2 天前的演示会话绝不能显示 1970：\(olderText)")
        XCTAssertTrue(olderText.contains("11月30日"), "2026-12-02 往前 2 天应为 11月30日：\(olderText)")
    }
}

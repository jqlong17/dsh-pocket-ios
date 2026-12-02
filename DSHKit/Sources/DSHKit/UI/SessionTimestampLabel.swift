import Foundation

/// 会话行副标题：最后一次对话的时间。
///
/// 为什么要有它：列表里每一行原来都写「对话记录」——同一句话重复 N 遍等于没有信息。
/// 换成最后活动时间，用户扫一眼就能区分「昨天聊的」和「上个月聊的」。
///
/// 用 `doesRelativeDateFormatting` 会产生「今天 12:23」这种系统说法，但它的"今天"
/// 取的是真实当前时间，单测无法注入——所以这里自己按 `calendar` 判断，
/// 只把「今天 / 昨天」两个字交给调用方（App 的 L10n）传进来。
public enum SessionTimestampLabel {
    /// - Parameter lastActivityMilliseconds: **毫秒**时间戳（DSH 的 `updatedAt` 就是这个单位）。
    ///   本仓库曾把新建会话的 `updatedAt` 写成秒，导致排序/展示错位，所以单位写在参数名里。
    public static func make(lastActivityMilliseconds: Double,
                            now: Date = Date(),
                            calendar: Calendar = .current,
                            locale: Locale = .current,
                            timeZone: TimeZone = .current,
                            todayLabel: String,
                            yesterdayLabel: String) -> String {
        guard lastActivityMilliseconds > 0 else { return "" }
        let date = Date(timeIntervalSince1970: lastActivityMilliseconds / 1000)
        let clock = formatter("jm", locale: locale, timeZone: timeZone).string(from: date)

        if calendar.isDate(date, inSameDayAs: now) {
            return "\(todayLabel) \(clock)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "\(yesterdayLabel) \(clock)"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let day = formatter(sameYear ? "MMMd" : "yMMMd", locale: locale, timeZone: timeZone)
            .string(from: date)
        return "\(day) \(clock)"
    }

    private static func formatter(_ template: String, locale: Locale, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
}
